// =============================================================================
// CLIENTE DA API (Pessoa A)
//
// É a única parte do app que fala diretamente com a internet. Ela:
//   1. monta o pedido (POST com a consulta GraphQL em JSON);
//   2. espera a resposta, com tempo limite;
//   3. confere se a resposta é válida;
//   4. devolve o JSON pronto OU lança uma FalhaRepositorio explicando o erro.
//
// Ela NÃO sabe o que é uma Estacao nem guarda nada no celular: isso fica com
// o ConversorJson (JSON -> modelos) e o EstacaoRepositoryApi (cache/memória).
// =============================================================================

import 'dart:async'; // TimeoutException
import 'dart:convert'; // jsonEncode / jsonDecode / utf8 / latin1
import 'dart:io'; // SocketException (sem internet) e TlsException (erro HTTPS)

import 'package:http/http.dart' as http; // pacote que faz as requisições HTTP

import '../../dominio/modelos/serie_historica.dart'; // IntervaloSerie
import '../../dominio/repositorios/estacao_repository.dart'; // FalhaRepositorio e TipoFalha
import 'consultas.dart'; // textos fixos das consultas GraphQL
import 'datas_api.dart'; // formatarParaApi (datas no horário de Brasília)

/// Faz as duas consultas da API e transforma qualquer problema em
/// [FalhaRepositorio] (HM-09). Não conhece cache nem modelos: devolve o JSON
/// já decodificado e validado.
///
/// Erros tratados (ver docs/api.md, seção "Erros"):
/// - sem internet → [TipoFalha.semConexao]
/// - demora além do limite → [TipoFalha.tempoEsgotado]
/// - `errors` no corpo, mesmo com HTTP 200 → tipo conforme `extensions.code`
/// - 5xx, página HTML, 4xx → [TipoFalha.servicoIndisponivel]
/// - mais de 120 requisições/min → [TipoFalha.limiteExcedido]
/// - corpo que não é JSON ou sem `data` → [TipoFalha.respostaInvalida]
class ClienteApi {
  /// Todos os parâmetros são opcionais. Nos testes passamos um `cliente`
  /// falso (MockClient) para simular a API sem internet; no app de verdade
  /// usamos os valores padrão.
  ClienteApi({
    http.Client? cliente,
    Uri? endereco,
    this.tempoLimite = const Duration(seconds: 25),
    this.tempoLimiteSerie = const Duration(seconds: 45),
  })  : _cliente = cliente ?? http.Client(), // `??` = "se for null, use isto"
        endereco = endereco ?? enderecoProducao;

  /// Endereço oficial da API (sempre HTTPS).
  static final Uri enderecoProducao =
      Uri.parse('https://redehidrometeorologica.defesacivil.rs.gov.br/graphql');

  /// Objeto do pacote `http` que de fato envia os pedidos.
  final http.Client _cliente;

  /// Para onde os pedidos vão.
  final Uri endereco;

  /// Limite da tags_data (cerca de 320 KB).
  final Duration tempoLimite;

  /// Limite da historic, que demora mais em períodos longos.
  final Duration tempoLimiteSerie;

  /// Dados atuais de todas as estações.
  ///
  /// O corpo enviado fica assim: `{"query": "query Tags_data { ... }"}`.
  Future<Map<String, dynamic>> buscarTagsData() =>
      _consultar({'query': consultaTagsData}, tempoLimite);

  /// Série de uma estação. As datas vão em horário de Brasília.
  ///
  /// O corpo enviado fica assim:
  /// `{"query": "query Historic(...) {...}", "variables": {"stationCode": ..., ...}}`.
  /// As variáveis vão separadas da consulta porque a API só aceita o texto
  /// da consulta exatamente igual ao combinado (ver consultas.dart).
  Future<Map<String, dynamic>> buscarHistorico(
    String codigo, {
    required DateTime inicio,
    required DateTime fim,
    required IntervaloSerie intervalo,
  }) =>
      _consultar({
        'query': consultaHistoric,
        'variables': {
          'stationCode': codigo,
          'startDate': formatarParaApi(inicio),
          'endDate': formatarParaApi(fim),
          'interval': intervalo.valorApi, // ex.: "HOUR_1"
        },
      }, tempoLimiteSerie);

  /// Libera a conexão. Chamar quando o cliente não for mais usado.
  void fechar() => _cliente.close();

  /// Envia o POST e devolve o JSON validado. Toda exceção de rede vira uma
  /// [FalhaRepositorio], para as telas só precisarem tratar um tipo de erro.
  Future<Map<String, dynamic>> _consultar(Map<String, Object> corpo, Duration limite) async {
    final http.Response resposta;
    try {
      resposta = await _cliente
          .post(
            endereco,
            headers: const {
              'Content-Type': 'application/json', // estamos enviando JSON
              'Accept': 'application/json', // e queremos JSON de volta
            },
            body: jsonEncode(corpo), // Map do Dart -> texto JSON
          )
          // Se a API não responder dentro do limite, lança TimeoutException.
          .timeout(limite);
    } on TimeoutException {
      // API muito lenta (ou celular com sinal muito fraco).
      throw FalhaRepositorio(TipoFalha.tempoEsgotado, 'sem resposta em ${limite.inSeconds} s');
    } on SocketException catch (e) {
      // Não conseguiu nem abrir conexão: modo avião, sem Wi-Fi/dados, etc.
      throw FalhaRepositorio(TipoFalha.semConexao, e.message);
    } on TlsException catch (e) {
      // Problema no certificado HTTPS do servidor.
      throw FalhaRepositorio(TipoFalha.servicoIndisponivel, 'TLS: ${e.message}');
    } on http.ClientException catch (e) {
      // o IOClient embrulha SocketException ("Failed host lookup") em ClientException
      throw FalhaRepositorio(TipoFalha.semConexao, e.message);
    }
    // Chegou resposta: agora confere se ela presta.
    return interpretarResposta(resposta.statusCode, resposta.bodyBytes);
  }

  /// Valida a resposta e devolve o JSON. Separado para facilitar os testes.
  ///
  /// A ordem das verificações importa:
  /// 1. limite de requisições (pode vir como 429 ou como texto no corpo);
  /// 2. tenta transformar o texto em JSON;
  /// 3. se o JSON tem `errors`, o GraphQL recusou algo (mesmo com HTTP 200);
  /// 4. status HTTP fora de 2xx (ex.: 504 com página HTML);
  /// 5. corpo vazio, não-JSON ou sem o campo `data`.
  static Map<String, dynamic> interpretarResposta(int status, List<int> bytes) {
    final texto = decodificar(bytes); // bytes -> texto

    // 1. Passou de 120 requisições por minuto?
    if (status == 429 || texto.contains('ThrottlerException') || texto.contains('Too Many Requests')) {
      throw const FalhaRepositorio(TipoFalha.limiteExcedido, 'mais de 120 requisições por minuto');
    }

    // 2. Tenta ler como JSON. Se não for JSON (ex.: página HTML), fica null.
    Object? json;
    try {
      json = texto.trim().isEmpty ? null : jsonDecode(texto);
    } on FormatException {
      json = null;
    }

    // 3. Erro do GraphQL: a resposta é JSON, mas com a lista `errors`.
    if (json is Map<String, dynamic>) {
      final erros = json['errors'];
      if (erros is List && erros.isNotEmpty) throw _falhaDoErro(erros.first, status);
    }

    // 4. Status HTTP de erro (4xx ou 5xx).
    if (status < 200 || status >= 300) {
      throw FalhaRepositorio(TipoFalha.servicoIndisponivel, 'HTTP $status');
    }
    // 5. Status OK, mas o conteúdo não é o que esperávamos.
    if (json is! Map<String, dynamic>) {
      throw FalhaRepositorio(
        TipoFalha.respostaInvalida,
        texto.trim().isEmpty ? 'corpo vazio' : 'corpo não é JSON',
      );
    }
    if (json['data'] is! Map) {
      throw const FalhaRepositorio(TipoFalha.respostaInvalida, 'resposta sem "data"');
    }
    // Tudo certo: devolve o JSON inteiro (o ConversorJson lê o `data`).
    return json;
  }

  /// Traduz um item da lista `errors` do GraphQL para o nosso [TipoFalha],
  /// usando o código em `extensions.code` (ex.: NOT_FOUND).
  static FalhaRepositorio _falhaDoErro(Object? erro, int status) {
    String? codigo;
    String? mensagem;
    if (erro is Map) {
      mensagem = erro['message']?.toString(); // `?.` = só chama se não for null
      final extensoes = erro['extensions'];
      if (extensoes is Map) codigo = extensoes['code']?.toString();
    }
    // Texto técnico só para o log (a tela escolhe a mensagem pelo tipo).
    final detalhe = '${codigo ?? 'HTTP $status'}: ${mensagem ?? 'sem mensagem'}';
    // `switch` como expressão: escolhe o tipo de falha conforme o código.
    final tipo = switch (codigo) {
      'NOT_FOUND' => TipoFalha.naoEncontrado, // estação não existe
      'BAD_REQUEST' || 'BAD_USER_INPUT' => TipoFalha.periodoInvalido, // datas recusadas
      'TOO_MANY_REQUESTS' || 'THROTTLED' => TipoFalha.limiteExcedido,
      _ when (mensagem ?? '').contains('Too Many Requests') => TipoFalha.limiteExcedido,
      // QUERY_NOT_ALLOWED e demais: problema do lado da API ou da consulta
      _ => TipoFalha.servicoIndisponivel,
    };
    return FalhaRepositorio(tipo, detalhe);
  }

  /// A API responde em UTF-8, mas algumas mensagens de erro chegam em
  /// ISO-8859-1. Tenta UTF-8 e, se não for válido, cai para Latin-1.
  /// (Sem isso, acentos como "ç" e "ã" virariam lixo ou dariam erro.)
  static String decodificar(List<int> bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes);
    }
  }
}

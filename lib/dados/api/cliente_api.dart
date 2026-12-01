  import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../dominio/modelos/serie_historica.dart';
import '../../dominio/repositorios/estacao_repository.dart';
import 'consultas.dart';
import 'datas_api.dart';

/// Cliente HTTP da API da Defesa Civil. É a única classe do app que acessa a
/// internet.
///
/// Responsável por:
/// - enviar as duas consultas GraphQL (tags_data e historic) por POST;
/// - controlar o tempo limite de cada uma;
/// - validar a resposta e devolver o JSON já decodificado;
/// - transformar qualquer erro em [FalhaRepositorio], pra tela só ter que
///   tratar um tipo de erro.
///
/// Não guarda cache e não conhece os modelos (Estacao, Medicao...). Isso fica
/// com o EstacaoRepositoryApi e o ConversorJson.
///
/// Erros tratados (detalhes em docs/api.md):
/// - sem internet → [TipoFalha.semConexao]
/// - demorou demais → [TipoFalha.tempoEsgotado]
/// - `errors` no corpo, mesmo com HTTP 200 → depende do `extensions.code`
/// - 5xx, página HTML, 4xx → [TipoFalha.servicoIndisponivel]
/// - mais de 120 requisições/min → [TipoFalha.limiteExcedido]
/// - corpo vazio, que não é JSON ou sem `data` → [TipoFalha.respostaInvalida]
class ClienteApi {
  /// Nos testes eu passo um `cliente` falso (MockClient) pra simular a API.
  /// No app fica tudo no padrão.
  ClienteApi({
    http.Client? cliente,
    Uri? endereco,
    this.tempoLimite = const Duration(seconds: 25),
    this.tempoLimiteSerie = const Duration(seconds: 45),
  })  : _cliente = cliente ?? http.Client(),
        endereco = endereco ?? enderecoProducao;

  static final Uri enderecoProducao =
      Uri.parse('https://redehidrometeorologica.defesacivil.rs.gov.br/graphql');

  final http.Client _cliente;
  final Uri endereco;

  /// Tempo limite da tags_data (a resposta tem uns 320 KB).
  final Duration tempoLimite;

  /// Tempo limite da historic. É maior porque períodos longos demoram mais.
  final Duration tempoLimiteSerie;

  /// Busca os dados atuais de todas as estações.
  Future<Map<String, dynamic>> buscarTagsData() =>
      _consultar({'query': consultaTagsData}, tempoLimite);

  /// Busca o histórico de uma estação. As datas são convertidas pra horário
  /// de Brasília antes de ir.
  Future<Map<String, dynamic>> buscarHistorico(
    String codigo, {
    required DateTime inicio,
    required DateTime fim,
    required IntervaloSerie intervalo,
  }) =>
      _consultar({
        'query': consultaHistoric,
        // os valores vão separados da consulta, porque o texto da consulta
        // não pode mudar
        'variables': {
          'stationCode': codigo,
          'startDate': formatarParaApi(inicio),
          'endDate': formatarParaApi(fim),
          'interval': intervalo.valorApi,
        },
      }, tempoLimiteSerie);

  void fechar() => _cliente.close();

  /// Faz o POST e converte os erros de rede em [FalhaRepositorio].
  Future<Map<String, dynamic>> _consultar(Map<String, Object> corpo, Duration limite) async {
    final http.Response resposta;
    try {
      resposta = await _cliente
          .post(
            endereco,
            headers: const {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: jsonEncode(corpo),
          )
          .timeout(limite);
    } on TimeoutException {
      throw FalhaRepositorio(TipoFalha.tempoEsgotado, 'sem resposta em ${limite.inSeconds} s');
    } on SocketException catch (e) {
      // sem conexão (modo avião, sem wifi/dados...)
      throw FalhaRepositorio(TipoFalha.semConexao, e.message);
    } on TlsException catch (e) {
      // problema no certificado HTTPS do servidor
      throw FalhaRepositorio(TipoFalha.servicoIndisponivel, 'TLS: ${e.message}');
    } on http.ClientException catch (e) {
      // o IOClient embrulha SocketException ("Failed host lookup") em ClientException
      throw FalhaRepositorio(TipoFalha.semConexao, e.message);
    }
    return interpretarResposta(resposta.statusCode, resposta.bodyBytes);
  }

  /// Valida a resposta e devolve o JSON. Deixei separado e estático pra
  /// conseguir testar sem precisar de rede.
  ///
  /// A ordem das verificações importa: primeiro o limite de requisições,
  /// depois os `errors` do GraphQL (que podem vir com HTTP 200), depois o
  /// status HTTP e por último se o corpo é um JSON com `data`.
  static Map<String, dynamic> interpretarResposta(int status, List<int> bytes) {
    final texto = decodificar(bytes);

    if (status == 429 || texto.contains('ThrottlerException') || texto.contains('Too Many Requests')) {
      throw const FalhaRepositorio(TipoFalha.limiteExcedido, 'mais de 120 requisições por minuto');
    }

    // se não for JSON (ex.: página HTML de erro), fica null
    Object? json;
    try {
      json = texto.trim().isEmpty ? null : jsonDecode(texto);
    } on FormatException {
      json = null;
    }

    // GraphQL pode responder 200 com a lista "errors" no corpo
    if (json is Map<String, dynamic>) {
      final erros = json['errors'];
      if (erros is List && erros.isNotEmpty) throw _falhaDoErro(erros.first, status);
    }

    if (status < 200 || status >= 300) {
      throw FalhaRepositorio(TipoFalha.servicoIndisponivel, 'HTTP $status');
    }
    if (json is! Map<String, dynamic>) {
      throw FalhaRepositorio(
        TipoFalha.respostaInvalida,
        texto.trim().isEmpty ? 'corpo vazio' : 'corpo não é JSON',
      );
    }
    if (json['data'] is! Map) {
      throw const FalhaRepositorio(TipoFalha.respostaInvalida, 'resposta sem "data"');
    }
    return json;
  }

  /// Converte um item de `errors` do GraphQL no [TipoFalha] certo, olhando
  /// o `extensions.code`.
  static FalhaRepositorio _falhaDoErro(Object? erro, int status) {
    String? codigo;
    String? mensagem;
    if (erro is Map) {
      mensagem = erro['message']?.toString();
      final extensoes = erro['extensions'];
      if (extensoes is Map) codigo = extensoes['code']?.toString();
    }
    // esse texto é só pro log, a tela escolhe a mensagem pelo tipo
    final detalhe = '${codigo ?? 'HTTP $status'}: ${mensagem ?? 'sem mensagem'}';
    final tipo = switch (codigo) {
      'NOT_FOUND' => TipoFalha.naoEncontrado,
      'BAD_REQUEST' || 'BAD_USER_INPUT' => TipoFalha.periodoInvalido,
      'TOO_MANY_REQUESTS' || 'THROTTLED' => TipoFalha.limiteExcedido,
      _ when (mensagem ?? '').contains('Too Many Requests') => TipoFalha.limiteExcedido,
      // QUERY_NOT_ALLOWED e o resto: problema do lado da API ou da consulta
      _ => TipoFalha.servicoIndisponivel,
    };
    return FalhaRepositorio(tipo, detalhe);
  }

  /// A API responde em UTF-8, mas algumas mensagens de erro chegam em
  /// Latin-1 (ISO-8859-1). Tento UTF-8 primeiro e, se der erro, uso Latin-1,
  /// senão os acentos quebravam.
  static String decodificar(List<int> bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes);
    }
  }
}

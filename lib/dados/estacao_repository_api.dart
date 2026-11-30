// =============================================================================
// REPOSITÓRIO REAL (Pessoa A)
//
// É a implementação "de verdade" do contrato EstacaoRepository (o mesmo que o
// mock segue). As telas chamam os métodos daqui sem saber de onde vem o dado.
//
// Ele junta as peças da camada de dados:
//   - ClienteApi ........ busca na internet
//   - ConversorJson ..... transforma JSON em Estacao / SerieHistorica
//   - CacheEstacoes ..... guarda a última resposta no celular (uso offline)
//   - FavoritosLocal .... guarda os códigos das favoritas
//
// E guarda também uma cópia EM MEMÓRIA (enquanto o app está aberto) para não
// consultar a API toda hora: ela tem limite de 120 requisições por minuto e
// só publica dado novo a cada 5 minutos.
// =============================================================================

import 'package:flutter/foundation.dart'; // debugPrint e @visibleForTesting

import '../dominio/modelos/estacao.dart';
import '../dominio/modelos/medicao.dart';
import '../dominio/modelos/serie_historica.dart';
import '../dominio/repositorios/estacao_repository.dart';
import 'api/cliente_api.dart';
import 'api/conversor_json.dart';
import 'local/cache_estacoes.dart';
import 'local/preferencias_locais.dart';

/// Implementação real do [EstacaoRepository]: API da Defesa Civil RS + cache
/// no aparelho + favoritos.
///
/// Ritmo de consulta (a API publica dado novo a cada 5 min e aceita no máximo
/// 120 requisições por minuto):
/// - `listarEstacoes` sem forçar devolve a cópia em memória até
///   `proximaAtualizacaoEm` (no máximo 10 min). Ao abrir o app, se o cache em
///   disco tem menos de 5 min, ele é usado sem ir à rede.
/// - Se a API falhar e houver cache, devolve o cache com
///   `origem == OrigemDados.cache` (a tela mostra "dados das HH:MM").
/// - A chuva de 72 h de cada estação fica guardada por 5 min.
class EstacaoRepositoryApi implements EstacaoRepository {
  /// Todas as dependências são opcionais: no app usamos as reais; nos testes
  /// passamos versões falsas (API simulada, pasta temporária, relógio fixo).
  EstacaoRepositoryApi({
    ClienteApi? api,
    CacheEstacoes? cache,
    FavoritosLocal? favoritos,
    DateTime Function()? agora,
    this.aoFavoritar,
  })  : _api = api ?? ClienteApi(),
        _cache = cache ?? CacheEstacoes(),
        _favoritos = favoritos ?? FavoritosLocal(),
        _agora = agora ?? DateTime.now;

  /// Validade padrão dos dados: a API atualiza a cada 5 min.
  static const Duration validade = Duration(minutes: 5);

  /// A API só guarda os últimos 3 meses; a margem evita a recusa na borda.
  static const Duration _margemHistorico = Duration(minutes: 5);

  final ClienteApi _api;
  final CacheEstacoes _cache;
  final FavoritosLocal _favoritos;

  /// "Relógio" do repositório. Normalmente é `DateTime.now`; nos testes é
  /// trocado por um horário fixo para os resultados serem previsíveis.
  final DateTime Function() _agora;

  /// Chamado quando o usuário marca uma favorita. O app usa para pedir a
  /// permissão de notificação em contexto (HM-07), e não logo ao abrir.
  final Future<void> Function()? aoFavoritar;

  /// Última leitura das estações guardada em memória.
  LeituraEstacoes? _memoria;

  /// Até quando [_memoria] pode ser usada sem consultar a API de novo.
  /// `null` = não vale (ex.: veio do cache porque a API falhou).
  DateTime? _validoAte;

  /// Requisição que está em andamento agora (se houver). Serve para que
  /// duas telas pedindo ao mesmo tempo esperem a MESMA resposta, em vez de
  /// fazer duas requisições iguais.
  Future<LeituraEstacoes>? _emAndamento;

  /// Chuva de 72 h já calculada, por código de estação, e até quando vale.
  final Map<String, ({double? mm72, DateTime ate})> _chuva72 = {};

  // ------------------------------------------------------------- estações

  @override
  Future<LeituraEstacoes> listarEstacoes({bool forcarAtualizacao = false}) {
    final memoria = _memoria;
    final validoAte = _validoAte;
    // Caminho rápido: há cópia em memória ainda válida e ninguém pediu para
    // forçar (o "puxar para atualizar" da tela força). Devolve na hora.
    if (!forcarAtualizacao && memoria != null && validoAte != null && _agora().isBefore(validoAte)) {
      return Future.value(memoria);
    }
    // duas telas pedindo ao mesmo tempo compartilham a mesma requisição
    // (`??=` só cria uma nova se `_emAndamento` for null; ao terminar,
    // `whenComplete` limpa a variável para a próxima vez).
    return _emAndamento ??= _carregar(forcarAtualizacao).whenComplete(() => _emAndamento = null);
  }

  /// Busca as estações, nesta ordem de preferência:
  /// 1. cache em disco recente (< 5 min), só na primeira abertura do app;
  /// 2. API;
  /// 3. se a API falhar: cache em disco de qualquer idade (modo offline);
  /// 4. se nem cache houver: repassa o erro para a tela.
  Future<LeituraEstacoes> _carregar(bool forcar) async {
    final agora = _agora();

    // 1. Acabou de abrir o app (memória vazia) e não é atualização forçada:
    // se o arquivo de cache é bem recente, usa ele e economiza uma consulta.
    if (!forcar && _memoria == null) {
      final guardada = await _lerCache();
      if (guardada != null && agora.difference(guardada.obtidoEm) < validade) {
        final leitura = _montarLeitura(guardada.json, guardada.obtidoEm, OrigemDados.rede);
        if (leitura != null) return _guardarEmMemoria(leitura, agora);
      }
    }

    try {
      // 2. Consulta a API e converte o JSON.
      final json = await _api.buscarTagsData();
      final estacoes = _converter(json);
      if (estacoes.isEmpty) {
        // Lista vazia é tratada como erro: não queremos sobrescrever um
        // cache bom com "nenhuma estação".
        throw const FalhaRepositorio(TipoFalha.respostaInvalida, 'lista de estações vazia');
      }
      await _salvarCache(json, agora); // guarda no disco para uso offline
      return _guardarEmMemoria(
        LeituraEstacoes(
          estacoes: estacoes,
          atualizadoEm: agora,
          proximaAtualizacaoEm: ConversorJson.proximaAtualizacao(json),
        ),
        agora,
      );
    } on FalhaRepositorio catch (falha) {
      // 3. A API falhou: tenta o cache em disco, mesmo antigo.
      debugPrint('EstacaoRepositoryApi: API falhou ($falha), tentando o cache');
      final guardada = await _lerCache();
      final leitura =
          guardada == null ? null : _montarLeitura(guardada.json, guardada.obtidoEm, OrigemDados.cache);
      // 4. Sem cache: lança de novo o mesmo erro para a tela mostrar.
      if (leitura == null) rethrow;
      // guarda para as telas, mas sem validade: a próxima chamada tenta a API de novo
      _memoria = leitura;
      _validoAte = null;
      return leitura;
    }
  }

  @override
  Future<Estacao> buscarEstacao(String codigo) async {
    // Reaproveita a lista (memória/cache/API) em vez de uma consulta própria:
    // a API não tem consulta de "uma estação só".
    final leitura = await listarEstacoes();
    final estacao = _encontrar(leitura.estacoes, codigo);
    if (estacao == null) throw FalhaRepositorio(TipoFalha.naoEncontrado, codigo);
    // Estação só de rio (sem pluviômetro) ou sem leitura: não há chuva de
    // 72 h para calcular.
    if (estacao.tipo == TipoEstacao.fluviometrica || estacao.medicao.horario == null) return estacao;
    try {
      // Devolve uma cópia da estação com `mm72` preenchido.
      return comChuva72h(estacao, await _calcularChuva72h(codigo));
    } on FalhaRepositorio catch (falha) {
      // sem as 72 h a classificação usa só 24 h e 48 h; não impede a tela
      debugPrint('EstacaoRepositoryApi: chuva de 72 h de $codigo indisponível ($falha)');
      return estacao;
    }
  }

  /// Chuva das últimas 72 h somando a série em blocos de 1 hora, porque a
  /// tags_data não traz esse acumulado. `null` se a série não tiver chuva.
  Future<double?> _calcularChuva72h(String codigo) async {
    final agora = _agora();
    // Já calculamos há menos de 5 min? Reaproveita.
    final guardado = _chuva72[codigo];
    if (guardado != null && agora.isBefore(guardado.ate)) return guardado.mm72;

    // Pede a série das últimas 72 h, de hora em hora (72 pontos).
    final serie = await buscarSerie(
      codigo,
      inicio: agora.subtract(const Duration(hours: 72)),
      fim: agora,
      intervalo: IntervaloSerie.hora1,
    );
    // Se nenhum ponto tiver chuva, o resultado é "sem dado" (null), e não 0.
    final temChuva = serie.pontos.any((p) => p.chuva != null);
    final mm72 = temChuva ? _arredondar(serie.chuvaAcumulada()) : null;
    _chuva72[codigo] = (mm72: mm72, ate: agora.add(validade)); // guarda por 5 min
    return mm72;
  }

  // ---------------------------------------------------------------- série

  @override
  Future<SerieHistorica> buscarSerie(
    String codigo, {
    required DateTime inicio,
    required DateTime fim,
    IntervaloSerie intervalo = IntervaloSerie.hora1,
  }) async {
    final agora = _agora();
    // Não faz sentido pedir dados do futuro: corta o fim em "agora".
    final fimAjustado = fim.isAfter(agora) ? agora : fim;
    // Valida ANTES de ir à rede, para não gastar uma requisição à toa.
    if (inicio.isBefore(limiteHistorico(agora))) {
      throw FalhaRepositorio(TipoFalha.periodoInvalido, 'a API só guarda os últimos 3 meses');
    }
    if (!inicio.isBefore(fimAjustado)) {
      throw const FalhaRepositorio(TipoFalha.periodoInvalido, 'início deve ser anterior ao fim');
    }
    final json = await _api.buscarHistorico(codigo, inicio: inicio, fim: fimAjustado, intervalo: intervalo);
    try {
      return ConversorJson.serie(json, codigo: codigo, inicio: inicio, fim: fimAjustado, intervalo: intervalo);
    } on FalhaRepositorio {
      rethrow; // já está no formato certo
    } catch (e) {
      // Qualquer outro erro inesperado na conversão vira "resposta inválida",
      // para a tela continuar recebendo só FalhaRepositorio.
      throw FalhaRepositorio(TipoFalha.respostaInvalida, 'série: $e');
    }
  }

  /// Data mais antiga que a consulta historic aceita.
  /// (Hoje menos 3 meses, mais 5 minutos de folga.)
  static DateTime limiteHistorico(DateTime agora) =>
      DateTime(agora.year, agora.month - 3, agora.day, agora.hour, agora.minute, agora.second)
          .add(_margemHistorico);

  // ------------------------------------------------------------ favoritos

  @override
  Future<Set<String>> listarFavoritos() => _favoritos.listar();

  @override
  Future<void> definirFavorito(String codigo, {required bool favorito}) async {
    await _favoritos.definir(codigo, favorito: favorito);
    final callback = aoFavoritar;
    // Só ao MARCAR (não ao desmarcar) chama o aviso, que pede a permissão
    // de notificação. Se der erro ali, o favorito já foi salvo: só registra.
    if (favorito && callback != null) {
      try {
        await callback();
      } catch (e) {
        debugPrint('EstacaoRepositoryApi: aoFavoritar falhou ($e)');
      }
    }
  }

  // -------------------------------------------------------------- interno

  /// Guarda a leitura em memória e decide até quando ela vale.
  LeituraEstacoes _guardarEmMemoria(LeituraEstacoes leitura, DateTime agora) {
    var ate = agora.add(validade); // padrão: 5 minutos
    final proxima = leitura.proximaAtualizacaoEm;
    // usa a promessa da API se for coerente (entre agora e 10 min)
    if (proxima != null && proxima.isAfter(agora) && proxima.isBefore(agora.add(validade * 2))) {
      ate = proxima;
    }
    _memoria = leitura;
    _validoAte = ate;
    return leitura;
  }

  /// Monta uma [LeituraEstacoes] a partir de um JSON guardado no cache.
  /// Devolve `null` (em vez de erro) se o JSON estiver estragado.
  LeituraEstacoes? _montarLeitura(Map<String, dynamic> json, DateTime obtidoEm, OrigemDados origem) {
    try {
      final estacoes = _converter(json);
      if (estacoes.isEmpty) return null;
      return LeituraEstacoes(
        estacoes: estacoes,
        atualizadoEm: obtidoEm, // hora em que o dado veio da API, não "agora"
        proximaAtualizacaoEm: ConversorJson.proximaAtualizacao(json),
        origem: origem,
      );
    } on FalhaRepositorio {
      return null;
    }
  }

  /// Converte o JSON garantindo que qualquer erro vire [FalhaRepositorio].
  List<Estacao> _converter(Map<String, dynamic> json) {
    try {
      return ConversorJson.estacoes(json);
    } on FalhaRepositorio {
      rethrow;
    } catch (e) {
      throw FalhaRepositorio(TipoFalha.respostaInvalida, 'estações: $e');
    }
  }

  /// Lê o cache sem nunca lançar erro: problema no disco = "sem cache".
  Future<RespostaGuardada?> _lerCache() async {
    try {
      return await _cache.ler();
    } catch (e) {
      debugPrint('EstacaoRepositoryApi: não foi possível ler o cache ($e)');
      return null;
    }
  }

  /// Salva o cache sem nunca lançar erro (ex.: disco cheio).
  Future<void> _salvarCache(Map<String, dynamic> json, DateTime obtidoEm) async {
    try {
      await _cache.salvar(json, obtidoEm);
    } catch (e) {
      // sem cache o app continua funcionando, só não abre offline
      debugPrint('EstacaoRepositoryApi: não foi possível salvar o cache ($e)');
    }
  }

  /// Procura a estação pelo código na lista (ou `null`).
  static Estacao? _encontrar(List<Estacao> estacoes, String codigo) {
    for (final estacao in estacoes) {
      if (estacao.codigo == codigo) return estacao;
    }
    return null;
  }

  /// Arredonda para 2 casas decimais (ex.: 12.3456 -> 12.35).
  static double _arredondar(double valor) => (valor * 100).roundToDouble() / 100;
}

/// Cópia de [estacao] com a chuva de 72 h preenchida.
///
/// Os modelos do domínio são imutáveis (todos os campos `final`), então não
/// dá para só "trocar" o `mm72`: criamos uma estação nova copiando todos os
/// campos e mudando apenas esse. `@visibleForTesting` avisa que é pública
/// só para os testes poderem usar.
@visibleForTesting
Estacao comChuva72h(Estacao estacao, double? mm72) {
  final m = estacao.medicao;
  final c = m.chuva;
  return Estacao(
    codigo: estacao.codigo,
    nome: estacao.nome,
    latitude: estacao.latitude,
    longitude: estacao.longitude,
    altitude: estacao.altitude,
    regiao: estacao.regiao,
    bacia: estacao.bacia,
    coordenadoria: estacao.coordenadoria,
    tipo: estacao.tipo,
    emManutencao: estacao.emManutencao,
    medicao: Medicao(
      horario: m.horario,
      nivelRio: m.nivelRio,
      variacaoNivelRio: m.variacaoNivelRio,
      alertaRio: m.alertaRio,
      temLimiarRio: m.temLimiarRio,
      chuva: ChuvaAcumulada(
        mm5min: c.mm5min,
        mm1h: c.mm1h,
        mm3h: c.mm3h,
        mm6h: c.mm6h,
        mm12h: c.mm12h,
        mm24: c.mm24,
        mm48: c.mm48,
        mm72: mm72, // <- o único campo que muda
        mm7dias: c.mm7dias,
      ),
      temperatura: m.temperatura,
      sensacaoTermica: m.sensacaoTermica,
      umidade: m.umidade,
      pressao: m.pressao,
      ventoVelocidadeMedia: m.ventoVelocidadeMedia,
      ventoVelocidadeMaxima: m.ventoVelocidadeMaxima,
      ventoDirecao: m.ventoDirecao,
      radiacaoSolar: m.radiacaoSolar,
    ),
  );
}

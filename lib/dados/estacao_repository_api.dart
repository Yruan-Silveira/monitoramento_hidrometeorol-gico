import 'package:flutter/foundation.dart';

import '../dominio/modelos/estacao.dart';
import '../dominio/modelos/medicao.dart';
import '../dominio/modelos/serie_historica.dart';
import '../dominio/repositorios/estacao_repository.dart';
import 'api/cliente_api.dart';
import 'api/conversor_json.dart';
import 'local/cache_estacoes.dart';
import 'local/preferencias_locais.dart';

/// Implementação real do [EstacaoRepository], usando a API da Defesa Civil.
/// É a classe que as telas usam (através do contrato) quando o app roda com
/// dados reais.
///
/// Responsável por:
/// - decidir de onde vem o dado: memória, cache no celular ou API;
/// - devolver o cache quando a API falha, avisando que é dado antigo;
/// - calcular a chuva de 72 h de uma estação (a API não manda esse valor);
/// - validar o período antes de pedir o histórico;
/// - salvar e listar os favoritos.
///
/// Quem faz o trabalho pesado são as outras classes: [ClienteApi] (internet),
/// [ConversorJson] (JSON → modelos), [CacheEstacoes] e [FavoritosLocal]
/// (celular). Aqui eu só junto tudo e decido o que usar.
///
/// Como a API publica dado novo a cada 5 min e aceita no máximo 120
/// requisições por minuto, tentei evitar ao máximo ir na rede à toa:
/// - `listarEstacoes` sem forçar devolve o que está em memória até
///   `proximaAtualizacaoEm` (no máximo 10 min);
/// - ao abrir o app, se o cache do celular tem menos de 5 min, uso ele;
/// - se a API falhar e tiver cache, devolvo o cache com
///   `origem == OrigemDados.cache` (a tela mostra "dados das HH:MM");
/// - a chuva de 72 h de cada estação fica guardada por 5 min.
class EstacaoRepositoryApi implements EstacaoRepository {
  /// Tudo opcional: no app uso as classes reais, nos testes passo versões
  /// falsas (API simulada, pasta temporária, relógio fixo).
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

  /// A API atualiza a cada 5 min, então esse é o tempo que considero o dado
  /// válido.
  static const Duration validade = Duration(minutes: 5);

  /// A API só guarda 3 meses de histórico. Essa folga evita pedir bem no
  /// limite e ser recusado.
  static const Duration _margemHistorico = Duration(minutes: 5);

  final ClienteApi _api;
  final CacheEstacoes _cache;
  final FavoritosLocal _favoritos;

  /// Relógio. No app é DateTime.now, nos testes é um horário fixo.
  final DateTime Function() _agora;

  /// Chamado quando o usuário marca uma favorita. Uso pra pedir a permissão
  /// de notificação nessa hora, e não logo que o app abre (HM-07).
  final Future<void> Function()? aoFavoritar;

  /// Última leitura guardada em memória e até quando ela vale.
  /// `_validoAte` null = não vale (veio do cache porque a API falhou).
  LeituraEstacoes? _memoria;
  DateTime? _validoAte;

  /// Requisição que está rodando agora, se tiver alguma.
  Future<LeituraEstacoes>? _emAndamento;

  /// Chuva de 72 h já calculada por estação, e até quando vale.
  final Map<String, ({double? mm72, DateTime ate})> _chuva72 = {};

  // ------------------------------------------------------------- estações

  @override
  Future<LeituraEstacoes> listarEstacoes({bool forcarAtualizacao = false}) {
    final memoria = _memoria;
    final validoAte = _validoAte;
    // ainda tem dado válido em memória e ninguém pediu pra forçar
    if (!forcarAtualizacao && memoria != null && validoAte != null && _agora().isBefore(validoAte)) {
      return Future.value(memoria);
    }
    // se duas telas pedirem ao mesmo tempo, as duas esperam a mesma
    // requisição em vez de fazer duas
    return _emAndamento ??= _carregar(forcarAtualizacao).whenComplete(() => _emAndamento = null);
  }

  /// Ordem que eu sigo:
  /// 1. app acabou de abrir e o cache tem menos de 5 min → usa o cache;
  /// 2. busca na API;
  /// 3. API falhou → usa o cache, mesmo antigo;
  /// 4. não tem cache → repassa o erro pra tela.
  Future<LeituraEstacoes> _carregar(bool forcar) async {
    final agora = _agora();

    if (!forcar && _memoria == null) {
      final guardada = await _lerCache();
      if (guardada != null && agora.difference(guardada.obtidoEm) < validade) {
        final leitura = _montarLeitura(guardada.json, guardada.obtidoEm, OrigemDados.rede);
        if (leitura != null) return _guardarEmMemoria(leitura, agora);
      }
    }

    try {
      final json = await _api.buscarTagsData();
      final estacoes = _converter(json);
      if (estacoes.isEmpty) {
        // trato lista vazia como erro pra não apagar um cache bom
        throw const FalhaRepositorio(TipoFalha.respostaInvalida, 'lista de estações vazia');
      }
      await _salvarCache(json, agora);
      return _guardarEmMemoria(
        LeituraEstacoes(
          estacoes: estacoes,
          atualizadoEm: agora,
          proximaAtualizacaoEm: ConversorJson.proximaAtualizacao(json),
        ),
        agora,
      );
    } on FalhaRepositorio catch (falha) {
      debugPrint('EstacaoRepositoryApi: API falhou ($falha), tentando o cache');
      final guardada = await _lerCache();
      final leitura =
          guardada == null ? null : _montarLeitura(guardada.json, guardada.obtidoEm, OrigemDados.cache);
      if (leitura == null) rethrow;
      // guarda pras telas, mas sem validade: a próxima chamada tenta a API de novo
      _memoria = leitura;
      _validoAte = null;
      return leitura;
    }
  }

  @override
  Future<Estacao> buscarEstacao(String codigo) async {
    // a API não tem consulta de uma estação só, então pego da lista
    final leitura = await listarEstacoes();
    final estacao = _encontrar(leitura.estacoes, codigo);
    if (estacao == null) throw FalhaRepositorio(TipoFalha.naoEncontrado, codigo);
    // estação só de rio, ou sem leitura, não tem chuva de 72 h pra calcular
    if (estacao.tipo == TipoEstacao.fluviometrica || estacao.medicao.horario == null) return estacao;
    try {
      return comChuva72h(estacao, await _calcularChuva72h(codigo));
    } on FalhaRepositorio catch (falha) {
      // sem as 72 h a classificação usa só 24 h e 48 h, a tela abre igual
      debugPrint('EstacaoRepositoryApi: chuva de 72 h de $codigo indisponível ($falha)');
      return estacao;
    }
  }

  /// A tags_data não traz a chuva de 72 h, então eu peço o histórico das
  /// últimas 72 h de hora em hora e somo. Devolve null se nenhum ponto tiver
  /// chuva (sem dado é diferente de 0 mm).
  Future<double?> _calcularChuva72h(String codigo) async {
    final agora = _agora();
    final guardado = _chuva72[codigo];
    if (guardado != null && agora.isBefore(guardado.ate)) return guardado.mm72;

    final serie = await buscarSerie(
      codigo,
      inicio: agora.subtract(const Duration(hours: 72)),
      fim: agora,
      intervalo: IntervaloSerie.hora1,
    );
    final temChuva = serie.pontos.any((p) => p.chuva != null);
    final mm72 = temChuva ? _arredondar(serie.chuvaAcumulada()) : null;
    _chuva72[codigo] = (mm72: mm72, ate: agora.add(validade));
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
    final fimAjustado = fim.isAfter(agora) ? agora : fim; // não tem dado do futuro
    // valido antes de ir na rede pra não gastar requisição à toa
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
      rethrow;
    } catch (e) {
      // qualquer outro erro na conversão vira respostaInvalida
      throw FalhaRepositorio(TipoFalha.respostaInvalida, 'série: $e');
    }
  }

  /// Data mais antiga que a historic aceita (hoje - 3 meses, com uma folga).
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
    // só ao marcar. Se pedir a permissão der erro, o favorito já foi salvo
    if (favorito && callback != null) {
      try {
        await callback();
      } catch (e) {
        debugPrint('EstacaoRepositoryApi: aoFavoritar falhou ($e)');
      }
    }
  }

  // -------------------------------------------------------------- interno

  /// Guarda em memória e calcula até quando vale. Uso o horário que a API
  /// promete ter dado novo, se fizer sentido (entre agora e 10 min).
  LeituraEstacoes _guardarEmMemoria(LeituraEstacoes leitura, DateTime agora) {
    var ate = agora.add(validade);
    final proxima = leitura.proximaAtualizacaoEm;
    if (proxima != null && proxima.isAfter(agora) && proxima.isBefore(agora.add(validade * 2))) {
      ate = proxima;
    }
    _memoria = leitura;
    _validoAte = ate;
    return leitura;
  }

  /// Monta a leitura a partir do JSON do cache. Null se o JSON estiver ruim.
  LeituraEstacoes? _montarLeitura(Map<String, dynamic> json, DateTime obtidoEm, OrigemDados origem) {
    try {
      final estacoes = _converter(json);
      if (estacoes.isEmpty) return null;
      return LeituraEstacoes(
        estacoes: estacoes,
        atualizadoEm: obtidoEm, // horário em que veio da API, não o de agora
        proximaAtualizacaoEm: ConversorJson.proximaAtualizacao(json),
        origem: origem,
      );
    } on FalhaRepositorio {
      return null;
    }
  }

  /// Converte garantindo que qualquer erro vire FalhaRepositorio.
  List<Estacao> _converter(Map<String, dynamic> json) {
    try {
      return ConversorJson.estacoes(json);
    } on FalhaRepositorio {
      rethrow;
    } catch (e) {
      throw FalhaRepositorio(TipoFalha.respostaInvalida, 'estações: $e');
    }
  }

  /// Ler e salvar o cache nunca lançam erro: se der problema no disco, o app
  /// segue sem cache.
  Future<RespostaGuardada?> _lerCache() async {
    try {
      return await _cache.ler();
    } catch (e) {
      debugPrint('EstacaoRepositoryApi: não foi possível ler o cache ($e)');
      return null;
    }
  }

  Future<void> _salvarCache(Map<String, dynamic> json, DateTime obtidoEm) async {
    try {
      await _cache.salvar(json, obtidoEm);
    } catch (e) {
      // sem cache o app continua funcionando, só não abre offline
      debugPrint('EstacaoRepositoryApi: não foi possível salvar o cache ($e)');
    }
  }

  static Estacao? _encontrar(List<Estacao> estacoes, String codigo) {
    for (final estacao in estacoes) {
      if (estacao.codigo == codigo) return estacao;
    }
    return null;
  }

  /// Arredonda pra 2 casas.
  static double _arredondar(double valor) => (valor * 100).roundToDouble() / 100;
}

/// Devolve uma cópia da estação com a chuva de 72 h preenchida.
///
/// Os modelos são imutáveis (tudo final), então não tem como só trocar o
/// mm72: crio outra estação copiando todos os campos. Está pública só pros
/// testes usarem.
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
        mm72: mm72, // único campo que muda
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

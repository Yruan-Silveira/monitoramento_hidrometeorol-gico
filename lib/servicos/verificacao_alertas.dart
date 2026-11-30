// =============================================================================
// VERIFICAÇÃO DE ALERTAS DAS FAVORITAS (Pessoa A)
//
// Decide QUANDO o usuário deve ser notificado (HM-07). A ideia:
//   1. lê quais estações são favoritas;
//   2. busca o nível atual de cada uma;
//   3. compara com o nível guardado na verificação anterior;
//   4. se SUBIU para atenção ou acima, gera um aviso;
//   5. guarda os níveis atuais para a próxima comparação.
//
// A parte de comparar (detectarSubidas) é uma função "pura": não acessa
// internet nem disco. Isso facilita testar todas as regras isoladamente.
// =============================================================================

import 'package:flutter/foundation.dart'; // debugPrint

import '../dados/local/preferencias_locais.dart';
import '../dominio/modelos/estacao.dart';
import '../dominio/modelos/nivel_alerta.dart';
import '../dominio/repositorios/estacao_repository.dart';

/// Uma favorita cujo nível subiu desde a última verificação (HM-07).
class AvisoSubida {
  const AvisoSubida({required this.estacao, required this.anterior, required this.atual});

  final Estacao estacao;

  /// Nível na verificação anterior; `null` = primeira vez ou estava sem dado.
  final NivelAlerta? anterior;

  /// Nível agora (sempre atenção ou acima, senão não haveria aviso).
  final NivelAlerta atual;
}

/// Compara os níveis atuais das favoritas com os da última verificação.
///
/// Regras:
/// - só avisa a partir de [NivelAlerta.atencao] e só quando o nível SOBE;
/// - estação com dado atrasado, sem leitura ou em manutenção é ignorada (não
///   avisa e não mexe no nível guardado), para não avisar com dado velho;
/// - favorita vista pela primeira vez conta como se estivesse "normal": se já
///   estiver em atenção ou acima, avisa uma vez.
///
/// Devolve os avisos e os níveis que devem ser guardados para a próxima vez.
/// (O retorno é um "record" do Dart: dois valores com nome, `avisos` e `niveis`.)
({List<AvisoSubida> avisos, Map<String, NivelAlerta?> niveis}) detectarSubidas({
  required Map<String, NivelAlerta?> anteriores,
  required Iterable<Estacao> favoritas,
  required DateTime agora,
}) {
  final avisos = <AvisoSubida>[];
  final niveis = <String, NivelAlerta?>{};
  for (final estacao in favoritas) {
    final codigo = estacao.codigo;
    // Dado não confiável agora (atrasado/sem leitura/manutenção): não avisa
    // e mantém o nível anterior guardado, como se nada tivesse acontecido.
    if (estacao.situacao(agora) != SituacaoDado.atual) {
      if (anteriores.containsKey(codigo)) niveis[codigo] = anteriores[codigo];
      continue;
    }
    final atual = estacao.alerta; // o mais grave entre rio e chuva
    final anterior = anteriores[codigo];
    // Base de comparação: o nível anterior, ou "normal" se não havia.
    // Comparamos pelo `index` do enum (0 normal ... 3 emergência).
    final base = (anterior ?? NivelAlerta.normal).index;
    if (atual != null && atual.index >= NivelAlerta.atencao.index && atual.index > base) {
      avisos.add(AvisoSubida(estacao: estacao, anterior: anterior, atual: atual));
    }
    // Guarda o nível atual (mesmo que tenha descido): assim, se descer para
    // normal e subir de novo depois, o usuário é avisado outra vez.
    niveis[codigo] = atual;
  }
  return (avisos: avisos, niveis: niveis);
}

/// Busca os dados das favoritas, detecta subidas de nível e dispara as
/// notificações. Roda na tarefa periódica (a cada 15 min) e também pode ser
/// chamado com o app aberto.
class VerificadorAlertas {
  /// `notificar` é a função que mostra a notificação. No app é
  /// `Notificacoes.avisarSubida`; nos testes é uma função falsa que só anota
  /// os avisos recebidos. `niveis` e `agora` também são trocáveis nos testes.
  VerificadorAlertas({
    required this.repositorio,
    required this.notificar,
    NiveisNotificados? niveis,
    DateTime Function()? agora,
  })  : _niveis = niveis ?? NiveisNotificados(),
        _agora = agora ?? DateTime.now;

  final EstacaoRepository repositorio;
  final Future<void> Function(AvisoSubida aviso) notificar;
  final NiveisNotificados _niveis;
  final DateTime Function() _agora;

  /// Faz uma verificação e devolve quantas notificações foram enviadas.
  ///
  /// Lança [FalhaRepositorio] se a API falhar. Se só houver cache, não
  /// notifica (dado velho).
  Future<int> verificar() async {
    // 1. Sem favoritas, não há o que verificar. Limpa os níveis guardados
    //    (se o usuário favoritar de novo, começa do zero).
    final favoritos = await repositorio.listarFavoritos();
    if (favoritos.isEmpty) {
      await _niveis.salvar({});
      return 0;
    }

    // 2. Busca dados novos (forçando, para não usar memória antiga).
    final leitura = await repositorio.listarEstacoes(forcarAtualizacao: true);
    if (leitura.doCache) {
      // A API falhou e veio o cache: não notifica com dado velho.
      debugPrint('VerificadorAlertas: só há cache, verificação adiada');
      return 0;
    }

    // 3. Separa só as favoritas e completa cada uma com a chuva de 72 h.
    final favoritas = <Estacao>[];
    for (final estacao in leitura.estacoes) {
      if (!favoritos.contains(estacao.codigo)) continue;
      try {
        // buscarEstacao acrescenta a chuva de 72 h, que entra na classificação
        favoritas.add(await repositorio.buscarEstacao(estacao.codigo));
      } on FalhaRepositorio {
        // Se falhar, usa a versão sem 72 h (24 h e 48 h ainda classificam).
        favoritas.add(estacao);
      }
    }

    // 4. Compara com a verificação anterior.
    final resultado = detectarSubidas(
      anteriores: await _niveis.ler(),
      favoritas: favoritas,
      agora: _agora(),
    );
    // 5. Guarda os níveis ANTES de notificar: se a notificação falhar, não
    //    ficamos avisando a mesma coisa de novo a cada 15 min.
    await _niveis.salvar(resultado.niveis);
    for (final aviso in resultado.avisos) {
      await notificar(aviso);
    }
    debugPrint('VerificadorAlertas: ${favoritas.length} favorita(s), ${resultado.avisos.length} aviso(s)');
    return resultado.avisos.length;
  }
}

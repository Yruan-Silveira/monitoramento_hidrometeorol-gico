import 'package:flutter/foundation.dart';

import '../dados/local/preferencias_locais.dart';
import '../dominio/modelos/estacao.dart';
import '../dominio/modelos/nivel_alerta.dart';
import '../dominio/repositorios/estacao_repository.dart';

/// Um aviso de que o nível de uma favorita subiu.
///
/// Responsável só por levar os dados da notificação (estação, nível
/// anterior e nível atual) do [detectarSubidas] até quem mostra a
/// notificação.
class AvisoSubida {
  const AvisoSubida({required this.estacao, required this.anterior, required this.atual});

  final Estacao estacao;

  /// Nível na verificação anterior. Null = primeira vez ou estava sem dado.
  final NivelAlerta? anterior;

  /// Nível agora (sempre atenção ou acima, senão não teria aviso).
  final NivelAlerta atual;
}

/// Compara o nível atual das favoritas com o da última verificação e diz
/// quais subiram.
///
/// Regras:
/// - só avisa a partir de [NivelAlerta.atencao], e só quando o nível SOBE;
/// - estação com dado atrasado, sem leitura ou em manutenção é ignorada (não
///   avisa e mantém o nível que estava salvo), pra não avisar com dado velho;
/// - favorita nova conta como se estivesse "normal", então se ela já estiver
///   em atenção ou acima, avisa uma vez.
///
/// Deixei fora da classe e sem acessar rede nem disco pra conseguir testar
/// todas as regras fácil. Devolve os avisos e os níveis que devem ser salvos.
({List<AvisoSubida> avisos, Map<String, NivelAlerta?> niveis}) detectarSubidas({
  required Map<String, NivelAlerta?> anteriores,
  required Iterable<Estacao> favoritas,
  required DateTime agora,
}) {
  final avisos = <AvisoSubida>[];
  final niveis = <String, NivelAlerta?>{};
  for (final estacao in favoritas) {
    final codigo = estacao.codigo;
    if (estacao.situacao(agora) != SituacaoDado.atual) {
      if (anteriores.containsKey(codigo)) niveis[codigo] = anteriores[codigo];
      continue;
    }
    final atual = estacao.alerta; // o mais grave entre rio e chuva
    final anterior = anteriores[codigo];
    final base = (anterior ?? NivelAlerta.normal).index;
    if (atual != null && atual.index >= NivelAlerta.atencao.index && atual.index > base) {
      avisos.add(AvisoSubida(estacao: estacao, anterior: anterior, atual: atual));
    }
    // salvo mesmo se desceu: assim, se descer e subir de novo, avisa de novo
    niveis[codigo] = atual;
  }
  return (avisos: avisos, niveis: niveis);
}

/// Faz a verificação completa das favoritas (HM-07). É o que a tarefa em
/// segundo plano roda a cada 15 min.
///
/// Responsável por:
/// - buscar as favoritas e os dados atuais delas (com a chuva de 72 h);
/// - comparar com os níveis da última verificação ([detectarSubidas]);
/// - salvar os níveis novos;
/// - mandar notificar as que subiram.
///
/// Não notifica se a API falhou e só tiver cache, porque seria dado velho.
class VerificadorAlertas {
  /// `notificar` no app é o Notificacoes.avisarSubida. Nos testes passo uma
  /// função que só guarda os avisos numa lista.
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

  /// Faz uma verificação e devolve quantas notificações mandou.
  /// Lança [FalhaRepositorio] se a API falhar.
  Future<int> verificar() async {
    final favoritos = await repositorio.listarFavoritos();
    if (favoritos.isEmpty) {
      // sem favoritas limpa os níveis salvos, se favoritar de novo começa do zero
      await _niveis.salvar({});
      return 0;
    }

    final leitura = await repositorio.listarEstacoes(forcarAtualizacao: true);
    if (leitura.doCache) {
      debugPrint('VerificadorAlertas: só há cache, verificação adiada');
      return 0;
    }

    final favoritas = <Estacao>[];
    for (final estacao in leitura.estacoes) {
      if (!favoritos.contains(estacao.codigo)) continue;
      try {
        // buscarEstacao acrescenta a chuva de 72 h, que entra na classificação
        favoritas.add(await repositorio.buscarEstacao(estacao.codigo));
      } on FalhaRepositorio {
        // sem as 72 h ainda dá pra classificar por 24 h e 48 h
        favoritas.add(estacao);
      }
    }

    final resultado = detectarSubidas(
      anteriores: await _niveis.ler(),
      favoritas: favoritas,
      agora: _agora(),
    );
    // salvo antes de notificar: se a notificação falhar, não fica repetindo
    // o mesmo aviso a cada 15 min
    await _niveis.salvar(resultado.niveis);
    for (final aviso in resultado.avisos) {
      await notificar(aviso);
    }
    debugPrint('VerificadorAlertas: ${favoritas.length} favorita(s), ${resultado.avisos.length} aviso(s)');
    return resultado.avisos.length;
  }
}

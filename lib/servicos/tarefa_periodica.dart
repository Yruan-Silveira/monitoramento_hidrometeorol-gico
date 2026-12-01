// Tarefa em segundo plano que verifica as favoritas a cada 15 minutos, mesmo
// com o app fechado (HM-07).
//
// Uso o WorkManager do Android (pacote workmanager). Quem decide a hora exata
// de rodar é o Android, que pode atrasar um pouco pra economizar bateria, e
// a tarefa só roda com internet.
//
// Não tem classe aqui, só funções: o WorkManager exige que o ponto de
// entrada seja uma função de topo.

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import '../dados/estacao_repository_api.dart';
import '../dominio/repositorios/estacao_repository.dart';
import 'notificacoes.dart';
import 'verificacao_alertas.dart';

/// Nome da tarefa periódica que verifica as favoritas.
const String tarefaVerificarAlertas = 'verificar-alertas-favoritas';

/// Ponto de entrada da tarefa em segundo plano.
///
/// Roda num isolate separado, sem acesso a nada do app aberto, por isso crio
/// tudo de novo aqui (repositório, notificações). O `vm:entry-point` impede
/// o compilador de remover a função, já que ninguém do app chama ela
/// diretamente.
@pragma('vm:entry-point')
void despacharTarefas() {
  Workmanager().executeTask((tarefa, dados) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      await Notificacoes.inicializar();
      await VerificadorAlertas(
        repositorio: EstacaoRepositoryApi(),
        notificar: Notificacoes.avisarSubida,
      ).verificar();
    } on FalhaRepositorio catch (falha) {
      // sem rede ou API fora: tenta de novo na próxima janela de 15 min
      debugPrint('Tarefa $tarefa: $falha');
    } catch (e, pilha) {
      // erro inesperado: retornando false o WorkManager tenta de novo,
      // esperando cada vez mais
      debugPrint('Tarefa $tarefa falhou: $e\n$pilha');
      return false;
    }
    return true;
  });
}

/// Agenda a verificação a cada 15 minutos (é o mínimo que o Android deixa),
/// só com internet. Com `keep`, se já estiver agendada não reagenda, senão a
/// contagem dos 15 min recomeçava toda vez que o app abrisse.
Future<void> agendarVerificacaoPeriodica() async {
  await Workmanager().initialize(despacharTarefas);
  await Workmanager().registerPeriodicTask(
    tarefaVerificarAlertas,
    tarefaVerificarAlertas,
    frequency: const Duration(minutes: 15),
    constraints: Constraints(networkType: NetworkType.connected),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
  );
}

/// Cancela a tarefa. Ainda não é usada, deixei pronta caso o app ganhe uma
/// opção de desligar os alertas.
Future<void> cancelarVerificacaoPeriodica() => Workmanager().cancelByUniqueName(tarefaVerificarAlertas);

/// Liga as notificações e agenda a verificação. É chamada pelo injecao.dart.
/// Só faz algo no Android, e se der erro aqui o app abre normalmente.
Future<void> inicializarServicos() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await Notificacoes.inicializar();
    await agendarVerificacaoPeriodica();
  } catch (e) {
    debugPrint('inicializarServicos: $e');
  }
}

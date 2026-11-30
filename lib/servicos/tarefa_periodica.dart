// =============================================================================
// TAREFA PERIÓDICA EM SEGUNDO PLANO (Pessoa A)
//
// Usa o pacote workmanager (WorkManager do Android) para rodar a verificação
// das favoritas a cada ~15 minutos, MESMO COM O APP FECHADO. O Android decide
// o momento exato (pode atrasar para economizar bateria) e só roda quando há
// internet, por causa da restrição `NetworkType.connected`.
// =============================================================================

import 'package:flutter/foundation.dart'; // debugPrint, kIsWeb, defaultTargetPlatform
import 'package:flutter/widgets.dart'; // WidgetsFlutterBinding
import 'package:workmanager/workmanager.dart';

import '../dados/estacao_repository_api.dart';
import '../dominio/repositorios/estacao_repository.dart';
import 'notificacoes.dart';
import 'verificacao_alertas.dart';

/// Nome da tarefa periódica que verifica as favoritas.
const String tarefaVerificarAlertas = 'verificar-alertas-favoritas';

/// Ponto de entrada da tarefa em segundo plano. Roda num isolate separado,
/// mesmo com o app fechado. Precisa ser função de topo com
/// `vm:entry-point` para o compilador não removê-la.
///
/// "Isolate separado" = outra "instância" do Dart, sem acesso às variáveis
/// do app aberto. Por isso aqui criamos tudo de novo (repositório,
/// notificações) em vez de reaproveitar o que o app já tinha.
@pragma('vm:entry-point')
void despacharTarefas() {
  Workmanager().executeTask((tarefa, dados) async {
    WidgetsFlutterBinding.ensureInitialized(); // necessário para usar plugins
    try {
      await Notificacoes.inicializar();
      // Verifica as favoritas e notifica as que subiram de nível.
      await VerificadorAlertas(
        repositorio: EstacaoRepositoryApi(),
        notificar: Notificacoes.avisarSubida,
      ).verificar();
    } on FalhaRepositorio catch (falha) {
      // sem rede ou API fora: tenta de novo na próxima janela de 15 min
      debugPrint('Tarefa $tarefa: $falha');
    } catch (e, pilha) {
      // Erro inesperado (bug): registra e pede ao WorkManager para repetir.
      debugPrint('Tarefa $tarefa falhou: $e\n$pilha');
      return false; // o WorkManager tenta de novo com espera crescente
    }
    return true; // true = "deu certo", espera a próxima janela normal
  });
}

/// Agenda a verificação a cada 15 minutos (mínimo do Android), só com
/// internet. Se já estiver agendada, mantém a existente.
Future<void> agendarVerificacaoPeriodica() async {
  // Diz ao WorkManager qual função rodar quando a tarefa disparar.
  await Workmanager().initialize(despacharTarefas);
  await Workmanager().registerPeriodicTask(
    tarefaVerificarAlertas, // nome único (para não duplicar)
    tarefaVerificarAlertas, // nome da tarefa recebido em `executeTask`
    frequency: const Duration(minutes: 15),
    constraints: Constraints(networkType: NetworkType.connected), // só com internet
    // `keep`: se já existe, não reagenda (senão o relógio de 15 min
    // recomeçaria toda vez que o app fosse aberto).
    existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
  );
}

/// Cancela a tarefa periódica (não é usada hoje; fica disponível caso o app
/// ganhe uma opção de desligar os alertas).
Future<void> cancelarVerificacaoPeriodica() => Workmanager().cancelByUniqueName(tarefaVerificarAlertas);

/// Liga notificações e a verificação periódica. Chamado no `main`.
/// No Android apenas; em outras plataformas não faz nada. Falhas aqui não
/// impedem o app de abrir.
Future<void> inicializarServicos() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await Notificacoes.inicializar();
    await agendarVerificacaoPeriodica();
  } catch (e) {
    debugPrint('inicializarServicos: $e');
  }
}

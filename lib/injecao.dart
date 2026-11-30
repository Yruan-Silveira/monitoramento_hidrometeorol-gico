// =============================================================================
// INJEÇÃO DE DEPENDÊNCIAS (Pessoa A)
//
// Este arquivo é a "tomada" que liga as telas à camada de dados. As telas
// nunca criam o repositório sozinhas: o `main.dart` chama `criarRepositorio()`
// daqui e entrega o resultado para o app. Assim, para trocar dados de exemplo
// (mock) por dados reais da API, só este arquivo muda; nenhuma tela é tocada.
// =============================================================================

import 'dart:async'; // traz o `unawaited`, usado mais abaixo

import 'package:flutter/widgets.dart'; // traz o WidgetsFlutterBinding e o ValueNotifier

import 'dados/estacao_repository_api.dart'; // implementação real (API da Defesa Civil)
import 'dados/mock/estacao_repository_mock.dart'; // implementação com dados de exemplo
import 'dominio/repositorios/estacao_repository.dart'; // o contrato (interface) que as duas seguem
import 'servicos/notificacoes.dart'; // notificações locais
import 'servicos/tarefa_periodica.dart'; // verificação das favoritas a cada 15 min

/// `true` = API real da Defesa Civil; `false` = dados de exemplo (mock).
///
/// Padrão: API real (integração da semana 4). Para rodar com os dados de
/// exemplo, por exemplo sem internet ou para ver todos os casos de tela:
///
/// ```
/// flutter run --dart-define=API_REAL=false
/// ```
///
/// Como funciona: `bool.fromEnvironment` lê, NA HORA DA COMPILAÇÃO, o valor
/// passado com `--dart-define=API_REAL=...`. Se nada for passado, vale o
/// `defaultValue`. Por ser `const`, o valor fica "gravado" dentro do APK.
const bool usarApiReal = bool.fromEnvironment('API_REAL', defaultValue: true);

/// Único ponto onde se escolhe a implementação do repositório.
///
/// Com a API real, também liga as notificações e a verificação periódica das
/// favoritas (HM-07); a permissão de notificação é pedida quando o usuário
/// marca uma favorita. As telas não sabem qual implementação estão usando.
EstacaoRepository criarRepositorio() {
  // Modo de exemplo: devolve o mock e não liga notificação nenhuma.
  if (!usarApiReal) return EstacaoRepositoryMock();

  // Os plugins (notificações, WorkManager) só funcionam depois que o Flutter
  // se conecta ao Android. Esta linha garante essa conexão antes de usá-los,
  // porque aqui ainda estamos antes do `runApp`.
  WidgetsFlutterBinding.ensureInitialized();

  // Liga notificações e agenda a tarefa periódica SEM esperar terminar
  // (`unawaited`): o app abre na hora e os serviços sobem em paralelo.
  unawaited(inicializarServicos());

  // Cria o repositório real. O `aoFavoritar` é chamado toda vez que o usuário
  // marca uma favorita: é nesse momento que pedimos a permissão de
  // notificação, porque o usuário entende o motivo do pedido.
  return EstacaoRepositoryApi(
    aoFavoritar: () async {
      await Notificacoes.pedirPermissao();
    },
  );
}

/// Envia uma notificação de teste (critério de aceite: "demonstrar o
/// recebimento de uma notificação de teste"). Pede a permissão antes, se
/// preciso. Devolve `false` se o usuário não permitir notificações.
///
/// Funciona também com o mock: não depende da API.
///
/// É chamada pelo botão "Enviar notificação de teste" da tela Sobre.
Future<bool> enviarNotificacaoTeste() async {
  await Notificacoes.inicializar(); // prepara o plugin e o canal
  // Sem permissão não adianta tentar: avisa a tela devolvendo false.
  if (!await Notificacoes.pedirPermissao()) return false;
  await Notificacoes.enviarTeste(); // mostra a notificação na hora
  return true;
}

/// Código da estação cuja notificação o usuário tocou (HM-07). O `main.dart`
/// escuta, abre o detalhe e volta o valor para `null`. Com o mock nunca muda.
///
/// `ValueNotifier` é uma "caixinha" com um valor que avisa quem estiver
/// escutando sempre que o valor muda.
ValueNotifier<String?> get estacaoTocadaNaNotificacao => Notificacoes.estacaoTocada;

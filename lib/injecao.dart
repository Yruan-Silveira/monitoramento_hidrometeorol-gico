// Aqui é onde o app escolhe de onde vêm os dados.
//
// As telas não criam o repositório: o main.dart chama criarRepositorio() e
// passa o resultado pro app. Assim, pra trocar entre os dados de exemplo
// (mock) e a API real, só esse arquivo muda e nenhuma tela precisa saber.

import 'dart:async';

import 'package:flutter/widgets.dart';

import 'dados/estacao_repository_api.dart';
import 'dados/mock/estacao_repository_mock.dart';
import 'dominio/repositorios/estacao_repository.dart';
import 'servicos/notificacoes.dart';
import 'servicos/tarefa_periodica.dart';

/// `true` = API real da Defesa Civil; `false` = dados de exemplo (mock).
///
/// Padrão: API real (integração da semana 4). Para rodar com os dados de
/// exemplo, por exemplo sem internet ou para ver todos os casos de tela:
///
/// ```
/// flutter run --dart-define=API_REAL=false
/// ```
///
/// O valor é lido na compilação (`bool.fromEnvironment`), então fica fixo
/// dentro do APK.
const bool usarApiReal = bool.fromEnvironment('API_REAL', defaultValue: true);

/// Cria o repositório que o app vai usar.
///
/// Com a API real também liga as notificações e a verificação periódica das
/// favoritas (HM-07). A permissão de notificação só é pedida quando o usuário
/// marca uma favorita, que é quando faz sentido pra ele.
EstacaoRepository criarRepositorio() {
  if (!usarApiReal) return EstacaoRepositoryMock();
  // os plugins precisam disso antes do runApp
  WidgetsFlutterBinding.ensureInitialized();
  // não espera terminar: o app abre e os serviços sobem em paralelo
  unawaited(inicializarServicos());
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
/// Funciona também com o mock: não depende da API. É chamada pelo botão da
/// tela Sobre.
Future<bool> enviarNotificacaoTeste() async {
  await Notificacoes.inicializar();
  if (!await Notificacoes.pedirPermissao()) return false;
  await Notificacoes.enviarTeste();
  return true;
}

/// Código da estação cuja notificação o usuário tocou (HM-07). O `main.dart`
/// escuta, abre o detalhe e volta o valor para `null`. Com o mock nunca muda.
ValueNotifier<String?> get estacaoTocadaNaNotificacao => Notificacoes.estacaoTocada;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../dominio/modelos/nivel_alerta.dart';
import 'verificacao_alertas.dart';

/// Notificações locais do app (HM-07). Local = criada no próprio celular,
/// sem servidor de push.
///
/// Responsável por:
/// - inicializar o plugin e criar o canal de notificação do Android;
/// - pedir a permissão de notificação (Android 13+);
/// - montar e mostrar a notificação quando uma favorita sobe de nível;
/// - avisar o app quando o usuário toca numa notificação, pra abrir o
///   detalhe da estação (pelo [estacaoTocada]).
///
/// Quem decide QUANDO notificar é o VerificadorAlertas; aqui é só o COMO.
/// Tudo é static porque só existe um gerenciador de notificações no app.
abstract final class Notificacoes {
  static final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();

  /// No Android 8+ toda notificação pertence a um canal. O usuário vê esse
  /// nome nas configurações do app e pode desligar só esse canal.
  static const String canalId = 'alertas_estacoes';
  static const String _canalNome = 'Alertas das estações favoritas';
  static const String _canalDescricao =
      'Avisa quando o nível de uma estação favorita sobe para atenção, alerta ou emergência.';

  /// Ícone pequeno em android/app/src/main/res/drawable/ic_notificacao.xml.
  static const String _icone = 'ic_notificacao';

  /// Código da estação da notificação que o usuário tocou. O main.dart
  /// escuta essa variável e abre o detalhe.
  static final ValueNotifier<String?> estacaoTocada = ValueNotifier(null);

  static bool _iniciado = false;

  static AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  /// Prepara o plugin e cria o canal. Chamo ao abrir o app e também na
  /// tarefa em segundo plano, que roda em outro isolate.
  static Future<void> inicializar() async {
    if (_iniciado) return;
    await _plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings(_icone)),
      // toque na notificação com o app aberto ou em segundo plano
      onDidReceiveNotificationResponse: (resposta) {
        final codigo = resposta.payload;
        if (codigo != null && codigo.isNotEmpty) estacaoTocada.value = codigo;
      },
    );
    await _android?.createNotificationChannel(const AndroidNotificationChannel(
      canalId,
      _canalNome,
      description: _canalDescricao,
      importance: Importance.high,
    ));
    _iniciado = true;

    // app estava fechado e foi aberto pelo toque na notificação. Nesse caso
    // o callback de cima não é chamado, então pergunto pro plugin.
    final abertura = await _plugin.getNotificationAppLaunchDetails();
    final codigo = abertura?.notificationResponse?.payload;
    if ((abertura?.didNotificationLaunchApp ?? false) && codigo != null && codigo.isNotEmpty) {
      estacaoTocada.value = codigo;
    }
  }

  /// Pede a permissão (só aparece o diálogo no Android 13+, antes disso já
  /// vem liberada). Devolve se ficou permitido.
  static Future<bool> pedirPermissao() async {
    final android = _android;
    if (android == null) return false;
    if (await android.areNotificationsEnabled() ?? false) return true;
    return await android.requestNotificationsPermission() ?? false;
  }

  static Future<bool> permitidas() async => await _android?.areNotificationsEnabled() ?? false;

  /// Notificação de nível subindo numa favorita. Fica tipo:
  /// "Porto Alegre: Alerta" / "Subiu de Atenção para Alerta. Rio: Alerta ·
  /// Chuva 24 h: 42,0 mm. Alerta indicativo; siga a Defesa Civil (199)."
  static Future<void> avisarSubida(AvisoSubida aviso) async {
    await inicializar();
    final estacao = aviso.estacao;
    final medicao = estacao.medicao;
    // se o nível veio do rio, o mais alto se chama "Inundação"; da chuva, "Emergência"
    final rotulo = _rotulo(aviso.atual, rio: aviso.atual == medicao.alertaRio);
    final partes = <String>[
      if (medicao.alertaRio != null) 'Rio: ${medicao.alertaRio!.rotuloRio}',
      if (medicao.chuva.mm24 != null) 'Chuva 24 h: ${_mm(medicao.chuva.mm24!)}',
      if (medicao.chuva.mm72 != null) '72 h: ${_mm(medicao.chuva.mm72!)}',
    ];
    final antes = aviso.anterior == null ? '' : 'Subiu de ${aviso.anterior!.rotulo} para $rotulo. ';
    await _mostrar(
      id: _id(estacao.codigo),
      titulo: '${estacao.nome}: $rotulo',
      texto: '$antes${partes.join(' · ')}. Alerta indicativo; siga a Defesa Civil (199).',
      codigo: estacao.codigo, // vai no payload, é o que abre o detalhe
    );
  }

  /// Notificação de teste, pra conferir se o canal e a permissão estão ok.
  /// Usada pelo botão da tela Sobre.
  static Future<void> enviarTeste() async {
    await inicializar();
    await _mostrar(
      id: 1,
      titulo: 'Olho no Rio: notificação de teste',
      texto: 'As notificações estão funcionando. Você será avisado quando uma favorita subir de nível.',
    );
  }

  static Future<void> _mostrar({
    required int id,
    required String titulo,
    required String texto,
    String? codigo,
  }) =>
      _plugin.show(
        id: id, // mesmo id substitui a notificação anterior
        title: titulo,
        body: texto,
        payload: codigo,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            canalId,
            _canalNome,
            channelDescription: _canalDescricao,
            importance: Importance.high,
            priority: Priority.high,
            styleInformation: BigTextStyleInformation(texto), // texto inteiro ao expandir
          ),
        ),
      );

  static String _rotulo(NivelAlerta nivel, {required bool rio}) => rio ? nivel.rotuloRio : nivel.rotulo;

  /// 42.0 -> "42,0 mm"
  static String _mm(double valor) => '${valor.toStringAsFixed(1).replaceAll('.', ',')} mm';

  /// Um id por estação, assim a notificação nova substitui a anterior da
  /// mesma estação. Uso os números do código ("DCRS-00042" -> 1042).
  static int _id(String codigo) =>
      1000 + (int.tryParse(codigo.replaceAll(RegExp(r'\D'), '')) ?? codigo.hashCode.abs() % 100000);
}

// =============================================================================
// NOTIFICAÇÕES LOCAIS (Pessoa A)
//
// "Local" = a notificação é criada pelo próprio app no celular, sem servidor
// de push. Quem decide QUANDO notificar é a verificacao_alertas.dart; este
// arquivo só sabe COMO mostrar a notificação e o que fazer quando o usuário
// toca nela (abrir o detalhe da estação).
// =============================================================================

import 'package:flutter/foundation.dart'; // ValueNotifier
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../dominio/modelos/nivel_alerta.dart';
import 'verificacao_alertas.dart'; // AvisoSubida

/// Notificações locais do app (HM-07).
///
/// Para a tela de detalhe abrir quando o usuário toca numa notificação, as
/// telas escutam [estacaoTocada] (o valor é o código da estação).
///
/// Tudo aqui é `static`: existe um único "gerenciador de notificações" no
/// app inteiro, usado como `Notificacoes.inicializar()`, etc.
abstract final class Notificacoes {
  /// O plugin que conversa com o sistema de notificações do Android.
  static final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();

  /// No Android 8+ toda notificação pertence a um "canal". O usuário vê o
  /// nome e a descrição do canal em Configurações > Apps > Olho no Rio >
  /// Notificações, e pode desligar só este canal.
  static const String canalId = 'alertas_estacoes';
  static const String _canalNome = 'Alertas das estações favoritas';
  static const String _canalDescricao =
      'Avisa quando o nível de uma estação favorita sobe para atenção, alerta ou emergência.';

  /// Ícone pequeno em android/app/src/main/res/drawable/ic_notificacao.xml.
  static const String _icone = 'ic_notificacao';

  /// Código da estação da notificação tocada pelo usuário.
  /// O main.dart escuta esta "caixinha" e abre a tela de detalhe.
  static final ValueNotifier<String?> estacaoTocada = ValueNotifier(null);

  /// Evita inicializar o plugin duas vezes.
  static bool _iniciado = false;

  /// Atalho para a parte do plugin específica do Android (permissões, canais).
  /// `null` quando não estamos no Android.
  static AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  /// Prepara o plugin e cria o canal. Chamar uma vez ao abrir o app (e na
  /// tarefa em segundo plano, que roda em outro isolate).
  static Future<void> inicializar() async {
    if (_iniciado) return;
    await _plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings(_icone)),
      // Chamado quando o usuário toca numa notificação COM O APP ABERTO
      // (ou em segundo plano). O `payload` é o código da estação.
      onDidReceiveNotificationResponse: (resposta) {
        final codigo = resposta.payload;
        if (codigo != null && codigo.isNotEmpty) estacaoTocada.value = codigo;
      },
    );
    // Cria o canal (se já existir, o Android só ignora).
    await _android?.createNotificationChannel(const AndroidNotificationChannel(
      canalId,
      _canalNome,
      description: _canalDescricao,
      importance: Importance.high, // alta = aparece no topo da tela e faz som
    ));
    _iniciado = true;

    // app aberto pelo toque numa notificação
    // (caso em que o app estava FECHADO: o callback acima não é chamado,
    // então perguntamos ao plugin se foi uma notificação que abriu o app).
    final abertura = await _plugin.getNotificationAppLaunchDetails();
    final codigo = abertura?.notificationResponse?.payload;
    if ((abertura?.didNotificationLaunchApp ?? false) && codigo != null && codigo.isNotEmpty) {
      estacaoTocada.value = codigo;
    }
  }

  /// Pede a permissão de notificação (diálogo do sistema no Android 13+).
  /// Até o Android 12 já é concedida. Devolve se ficou permitida.
  static Future<bool> pedirPermissao() async {
    final android = _android;
    if (android == null) return false; // não é Android
    // Já permitido? Não incomoda o usuário com o diálogo.
    if (await android.areNotificationsEnabled() ?? false) return true;
    return await android.requestNotificationsPermission() ?? false;
  }

  /// Diz se as notificações estão permitidas agora.
  static Future<bool> permitidas() async => await _android?.areNotificationsEnabled() ?? false;

  /// Notificação de nível subindo numa favorita.
  ///
  /// Exemplo de resultado:
  ///   título: "Porto Alegre: Alerta"
  ///   texto:  "Subiu de Atenção para Alerta. Rio: Alerta · Chuva 24 h: 42,0 mm.
  ///            Alerta indicativo; siga a Defesa Civil (199)."
  static Future<void> avisarSubida(AvisoSubida aviso) async {
    await inicializar();
    final estacao = aviso.estacao;
    final medicao = estacao.medicao;
    // Se o nível veio do rio, o rótulo mais alto é "Inundação"; se veio da
    // chuva, é "Emergência".
    final rotulo = _rotulo(aviso.atual, rio: aviso.atual == medicao.alertaRio);
    // Monta só as partes que têm dado (o `if` dentro da lista pula as outras).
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
      codigo: estacao.codigo, // vai como payload: é o que abre o detalhe
    );
  }

  /// Notificação de teste, para conferir canal e permissão.
  static Future<void> enviarTeste() async {
    await inicializar();
    await _mostrar(
      id: 1,
      titulo: 'Olho no Rio: notificação de teste',
      texto: 'As notificações estão funcionando. Você será avisado quando uma favorita subir de nível.',
    );
  }

  /// Mostra de fato a notificação no Android.
  static Future<void> _mostrar({
    required int id,
    required String titulo,
    required String texto,
    String? codigo,
  }) =>
      _plugin.show(
        id: id, // mesmo id = substitui a notificação anterior com esse id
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
            // BigText = o texto longo aparece inteiro ao expandir a notificação
            styleInformation: BigTextStyleInformation(texto),
          ),
        ),
      );

  /// Rótulo do nível: "Inundação" para rio, "Emergência" para chuva.
  static String _rotulo(NivelAlerta nivel, {required bool rio}) => rio ? nivel.rotuloRio : nivel.rotulo;

  /// Formata milímetros no padrão brasileiro: 42.0 -> "42,0 mm".
  static String _mm(double valor) => '${valor.toStringAsFixed(1).replaceAll('.', ',')} mm';

  /// Um id por estação: a notificação nova substitui a anterior da mesma.
  /// Usa os dígitos do código ("DCRS-00042" -> 42 -> id 1042). Se não houver
  /// dígitos, usa um número derivado do texto (hashCode).
  static int _id(String codigo) =>
      1000 + (int.tryParse(codigo.replaceAll(RegExp(r'\D'), '')) ?? codigo.hashCode.abs() % 100000);
}

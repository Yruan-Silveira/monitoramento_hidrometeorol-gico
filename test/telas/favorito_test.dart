import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:olho_no_rio/dados/mock/estacao_repository_mock.dart';
import 'package:olho_no_rio/main.dart';

/// Repositório de exemplo em que a gravação da favorita demora ou falha.
class _RepositorioGravacaoControlada extends EstacaoRepositoryMock {
  _RepositorioGravacaoControlada() : super(atraso: Duration.zero, favoritosIniciais: {});

  /// Quando definido, a gravação só termina ao completar este futuro.
  Completer<void>? gravacao;

  @override
  Future<void> definirFavorito(String codigo, {required bool favorito}) async {
    final pendente = gravacao;
    if (pendente != null) await pendente.future;
    return super.definirFavorito(codigo, favorito: favorito);
  }
}

void main() {
  Future<_RepositorioGravacaoControlada> abrirLista(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);

    final repositorio = _RepositorioGravacaoControlada();
    await tester.pumpWidget(
      OlhoNoRioApp(repositorio: repositorio, mostrarMapaBase: false, atualizacaoAutomatica: null),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Estações')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'montenegro');
    await tester.pumpAndSettle();
    return repositorio;
  }

  testWidgets('a estrela muda na hora, mesmo com a gravação ainda em andamento', (tester) async {
    final repositorio = await abrirLista(tester);
    repositorio.gravacao = Completer<void>();

    await tester.tap(find.byTooltip('Adicionar aos favoritos'));
    await tester.pump();
    expect(find.byTooltip('Remover dos favoritos'), findsOneWidget);

    repositorio.gravacao!.complete();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remover dos favoritos'), findsOneWidget);
    expect(await repositorio.listarFavoritos(), contains('DCRS-00012'));
  });

  testWidgets('se a gravação falhar, a estrela volta e o app avisa', (tester) async {
    final repositorio = await abrirLista(tester);
    repositorio.gravacao = Completer<void>();

    await tester.tap(find.byTooltip('Adicionar aos favoritos'));
    await tester.pump();
    repositorio.gravacao!.completeError(Exception('SharedPreferencesApi has not been registered'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Adicionar aos favoritos'), findsOneWidget);
    expect(find.text('Não foi possível salvar a favorita. Tente de novo.'), findsOneWidget);
  });
}

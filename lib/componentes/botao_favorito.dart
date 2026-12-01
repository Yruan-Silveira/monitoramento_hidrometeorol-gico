import 'package:flutter/material.dart';

import '../nucleo/estado/estado_estacoes.dart';
import '../nucleo/tema/cores.dart';

/// Estrela de favoritar, usada na lista e no detalhe (HM-05).
///
/// Responde na hora ao toque; se a gravação no aparelho falhar, a estrela
/// volta ao estado anterior e um aviso explica o que houve.
class BotaoFavorito extends StatelessWidget {
  const BotaoFavorito({super.key, required this.codigo, this.cor});

  final String codigo;

  /// Cor da estrela desmarcada (na barra do topo do detalhe, branca).
  final Color? cor;

  @override
  Widget build(BuildContext context) {
    final estado = EstadoEstacoes.de(context);
    final favorita = estado.ehFavorita(codigo);
    return IconButton(
      tooltip: favorita ? 'Remover dos favoritos' : 'Adicionar aos favoritos',
      icon: Icon(favorita ? Icons.star : Icons.star_border),
      color: favorita ? CoresApp.atencao : cor,
      onPressed: () async {
        final mensagens = ScaffoldMessenger.of(context);
        if (!await estado.alternarFavorito(codigo)) {
          mensagens.showSnackBar(const SnackBar(content: Text('Não foi possível salvar a favorita. Tente de novo.')));
        }
      },
    );
  }
}

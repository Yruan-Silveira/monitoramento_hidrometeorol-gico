// =============================================================================
// PREFERÊNCIAS LOCAIS (Pessoa A)
//
// Pequenos dados guardados no celular com o pacote shared_preferences
// (no Android, ele salva num arquivo XML privado do app, no formato
// chave -> valor). Aqui ficam:
//   - FavoritosLocal ...... quais estações o usuário favoritou;
//   - NiveisNotificados ... último nível visto de cada favorita (para as
//                           notificações não repetirem).
// =============================================================================

import 'dart:convert'; // jsonEncode / jsonDecode

import 'package:shared_preferences/shared_preferences.dart';

import '../../dominio/modelos/nivel_alerta.dart';

/// Códigos das estações favoritas (HM-05), guardados no aparelho.
///
/// Fica salvo como uma lista de textos na chave `favoritos`,
/// ex.: `["DCRS-00001", "DCRS-00042"]`.
class FavoritosLocal {
  static const String chave = 'favoritos';

  /// Devolve os códigos favoritos como um conjunto (Set: sem repetidos).
  Future<Set<String>> listar() async {
    final prefs = await SharedPreferences.getInstance();
    // a tarefa em segundo plano roda em outro isolate: relê do disco
    // (o shared_preferences guarda uma cópia em memória; sem o reload,
    // poderíamos ler uma versão antiga).
    await prefs.reload();
    // `...?` espalha a lista no Set; se a lista for null, fica vazio.
    return {...?prefs.getStringList(chave)};
  }

  /// Marca (`favorito: true`) ou desmarca (`false`) uma estação.
  Future<void> definir(String codigo, {required bool favorito}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final atuais = {...?prefs.getStringList(chave)};
    // `add`/`remove` do Set devolvem true se algo mudou de fato.
    final mudou = favorito ? atuais.add(codigo) : atuais.remove(codigo);
    // Só grava se mudou; salva em ordem alfabética para ficar estável.
    if (mudou) await prefs.setStringList(chave, atuais.toList()..sort());
  }
}

/// Último nível visto de cada favorita, para a verificação em segundo plano
/// só notificar quando o nível SOBE (HM-07) e não repetir a notificação.
///
/// Fica salvo como texto JSON na chave `ultimos_niveis`, guardando o índice
/// do nível (0 normal, 1 atenção, 2 alerta, 3 emergência) ou null:
/// ex.: `{"DCRS-00001": 1, "DCRS-00042": null}`.
class NiveisNotificados {
  static const String chave = 'ultimos_niveis';

  /// Código → nível. Nível `null` = estava sem dado.
  Future<Map<String, NivelAlerta?>> ler() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final texto = prefs.getString(chave);
    if (texto == null) return {}; // primeira vez: nada guardado
    try {
      final mapa = jsonDecode(texto);
      if (mapa is! Map) return {};
      return {
        // Para cada par código/número, converte o número de volta em
        // NivelAlerta. `doStatusRio` faz exatamente isso: índice -> nível
        // (e devolve null para valores fora de 0..3).
        for (final MapEntry(:key, :value) in mapa.entries)
          key.toString(): value is int ? NivelAlerta.doStatusRio(value) : null,
      };
    } on FormatException {
      // Texto corrompido: começa do zero em vez de travar a verificação.
      return {};
    }
  }

  /// Substitui tudo o que estava guardado pelos [niveis] informados.
  Future<void> salvar(Map<String, NivelAlerta?> niveis) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      chave,
      // Guarda o `index` do enum (número), que é simples de salvar em JSON.
      jsonEncode({for (final MapEntry(:key, :value) in niveis.entries) key: value?.index}),
    );
  }
}

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../dominio/modelos/nivel_alerta.dart';

/// Favoritos do usuário salvos no celular (HM-05).
///
/// Responsável por:
/// - listar os códigos das estações favoritas;
/// - marcar e desmarcar uma estação.
///
/// Uso o shared_preferences, que guarda chave/valor num arquivo privado do
/// app. Fica salvo na chave `favoritos` como uma lista de códigos,
/// ex.: `["DCRS-00001", "DCRS-00042"]`.
class FavoritosLocal {
  static const String chave = 'favoritos';

  Future<Set<String>> listar() async {
    final prefs = await SharedPreferences.getInstance();
    // a tarefa em segundo plano roda em outro isolate: relê do disco
    // (senão posso ler uma cópia antiga que ficou em memória)
    await prefs.reload();
    return {...?prefs.getStringList(chave)};
  }

  Future<void> definir(String codigo, {required bool favorito}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final atuais = {...?prefs.getStringList(chave)};
    // add/remove devolvem true se algo mudou, aí só gravo quando precisa
    final mudou = favorito ? atuais.add(codigo) : atuais.remove(codigo);
    if (mudou) await prefs.setStringList(chave, atuais.toList()..sort());
  }
}

/// Último nível visto de cada favorita.
///
/// Responsável por guardar e ler esses níveis, pra verificação em segundo
/// plano só notificar quando o nível SOBE e não ficar repetindo a mesma
/// notificação (HM-07).
///
/// Fica salvo como JSON na chave `ultimos_niveis`, com o índice do nível
/// (0 normal, 1 atenção, 2 alerta, 3 emergência) ou null quando estava sem
/// dado. Ex.: `{"DCRS-00001": 1, "DCRS-00042": null}`.
class NiveisNotificados {
  static const String chave = 'ultimos_niveis';

  /// Código da estação → nível. Nível null = estava sem dado.
  Future<Map<String, NivelAlerta?>> ler() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final texto = prefs.getString(chave);
    if (texto == null) return {};
    try {
      final mapa = jsonDecode(texto);
      if (mapa is! Map) return {};
      return {
        // doStatusRio converte o número de volta pro NivelAlerta
        for (final MapEntry(:key, :value) in mapa.entries)
          key.toString(): value is int ? NivelAlerta.doStatusRio(value) : null,
      };
    } on FormatException {
      // texto corrompido: começa do zero em vez de travar a verificação
      return {};
    }
  }

  /// Substitui tudo o que estava salvo pelos níveis passados.
  Future<void> salvar(Map<String, NivelAlerta?> niveis) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      chave,
      jsonEncode({for (final MapEntry(:key, :value) in niveis.entries) key: value?.index}),
    );
  }
}

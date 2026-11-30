// =============================================================================
// CACHE EM DISCO (Pessoa A)
//
// Guarda no celular a última resposta da API que deu certo. Serve para:
//   - o app abrir mostrando dados mesmo sem internet (HM-09);
//   - não consultar a API de novo se o app foi reaberto há pouco.
// =============================================================================

import 'dart:convert'; // jsonEncode / jsonDecode
import 'dart:io'; // File, Directory

import 'package:path_provider/path_provider.dart'; // acha a pasta privada do app

/// Última resposta da tags_data guardada no aparelho, para o app abrir e
/// mostrar dados sem internet (HM-09).
class RespostaGuardada {
  const RespostaGuardada(this.json, this.obtidoEm);

  /// A resposta da API exatamente como veio (o JSON inteiro).
  final Map<String, dynamic> json;

  /// Quando a resposta veio da API.
  final DateTime obtidoEm;
}

/// Guarda a resposta inteira num arquivo da área privada do app.
///
/// A escrita é atômica (arquivo temporário + renomear): se o app morrer no
/// meio, o cache anterior continua válido.
///
/// Formato do arquivo:
/// `{"versao": 1, "obtidoEm": "2026-11-10T23:35:00Z", "resposta": {...}}`
class CacheEstacoes {
  /// `pasta` é opcional: nos testes passamos uma pasta temporária; no app
  /// usamos a pasta de suporte do aplicativo (outros apps não acessam).
  CacheEstacoes({Future<Directory> Function()? pasta}) : _pasta = pasta ?? getApplicationSupportDirectory;

  /// Nome do arquivo dentro da pasta do app.
  static const String nomeArquivo = 'cache_tags_data.json';

  /// Versão do formato. Se um dia o formato mudar, basta subir este número:
  /// arquivos antigos serão descartados em vez de lidos errado.
  static const int _versao = 1;

  final Future<Directory> Function() _pasta;

  /// Caminho completo do arquivo de cache.
  Future<File> _arquivo() async => File('${(await _pasta()).path}${Platform.pathSeparator}$nomeArquivo');

  /// Grava a resposta no disco.
  Future<void> salvar(Map<String, dynamic> json, DateTime obtidoEm) async {
    final arquivo = await _arquivo();
    final temporario = File('${arquivo.path}.tmp');
    final conteudo = jsonEncode({
      'versao': _versao,
      'obtidoEm': obtidoEm.toUtc().toIso8601String(), // guarda em UTC
      'resposta': json,
    });
    // 1º escreve num arquivo temporário (flush = garante que foi para o disco)
    await temporario.writeAsString(conteudo, flush: true);
    // 2º renomeia por cima do definitivo. Renomear é instantâneo, então
    // nunca fica um arquivo "meio escrito" no lugar do cache.
    await temporario.rename(arquivo.path);
  }

  /// A resposta guardada, ou `null` se não houver ou estiver corrompida
  /// (nesse caso o arquivo é apagado).
  Future<RespostaGuardada?> ler() async {
    final arquivo = await _arquivo();
    if (!await arquivo.exists()) return null; // nunca foi salvo
    try {
      final conteudo = jsonDecode(await arquivo.readAsString());
      // Confere se o arquivo tem o formato e a versão esperados.
      if (conteudo is Map<String, dynamic> && conteudo['versao'] == _versao) {
        final obtidoEm = DateTime.tryParse(conteudo['obtidoEm']?.toString() ?? '');
        final resposta = conteudo['resposta'];
        if (obtidoEm != null && resposta is Map<String, dynamic>) {
          return RespostaGuardada(resposta, obtidoEm.toLocal());
        }
      }
    } on FormatException {
      // cai no limpar abaixo
    }
    // Chegou aqui = arquivo inválido. Apaga para não tentar ler de novo.
    await limpar();
    return null;
  }

  /// Apaga o arquivo de cache, se existir.
  Future<void> limpar() async {
    final arquivo = await _arquivo();
    if (await arquivo.exists()) await arquivo.delete();
  }
}

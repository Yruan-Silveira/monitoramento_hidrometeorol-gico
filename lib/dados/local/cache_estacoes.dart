import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Uma resposta da tags_data que foi salva no celular, junto com o horário
/// em que ela veio da API.
///
/// Responsável só por carregar esses dois dados juntos entre o
/// [CacheEstacoes] e o repositório.
class RespostaGuardada {
  const RespostaGuardada(this.json, this.obtidoEm);

  /// A resposta da API inteira, do jeito que veio.
  final Map<String, dynamic> json;

  /// Quando a resposta veio da API.
  final DateTime obtidoEm;
}

/// Cache da última resposta boa da API, salvo num arquivo do celular.
///
/// Responsável por:
/// - salvar a resposta da tags_data num arquivo da pasta privada do app;
/// - ler esse arquivo de volta (pro app abrir sem internet, HM-09);
/// - descartar o arquivo se estiver corrompido ou numa versão antiga.
///
/// Formato do arquivo:
/// `{"versao": 1, "obtidoEm": "2026-11-10T23:35:00Z", "resposta": {...}}`
///
/// Na hora de salvar escrevo primeiro num arquivo .tmp e depois renomeio por
/// cima do original. Assim, se o app for fechado no meio da escrita, o cache
/// anterior continua inteiro.
class CacheEstacoes {
  /// A pasta é opcional pra eu conseguir usar uma pasta temporária nos testes.
  CacheEstacoes({Future<Directory> Function()? pasta}) : _pasta = pasta ?? getApplicationSupportDirectory;

  static const String nomeArquivo = 'cache_tags_data.json';

  /// Se um dia o formato do arquivo mudar, é só aumentar esse número que os
  /// arquivos antigos são descartados em vez de lidos errado.
  static const int _versao = 1;

  final Future<Directory> Function() _pasta;

  Future<File> _arquivo() async => File('${(await _pasta()).path}${Platform.pathSeparator}$nomeArquivo');

  Future<void> salvar(Map<String, dynamic> json, DateTime obtidoEm) async {
    final arquivo = await _arquivo();
    final temporario = File('${arquivo.path}.tmp');
    final conteudo = jsonEncode({
      'versao': _versao,
      'obtidoEm': obtidoEm.toUtc().toIso8601String(),
      'resposta': json,
    });
    await temporario.writeAsString(conteudo, flush: true);
    await temporario.rename(arquivo.path);
  }

  /// Devolve a resposta salva, ou null se não tiver nenhuma ou se o arquivo
  /// estiver estragado (nesse caso ele é apagado).
  Future<RespostaGuardada?> ler() async {
    final arquivo = await _arquivo();
    if (!await arquivo.exists()) return null;
    try {
      final conteudo = jsonDecode(await arquivo.readAsString());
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
    await limpar();
    return null;
  }

  Future<void> limpar() async {
    final arquivo = await _arquivo();
    if (await arquivo.exists()) await arquivo.delete();
  }
}

/// Funções pra converter horário entre o app e a API.
///
/// A API trabalha assim:
/// - `timestamp` (tags_data) e `ts` (historic) vêm sem fuso, no horário de
///   Brasília. Ex.: `2026-11-10T20:35:00.000`
/// - `proximaAtualizacaoEm` vem em UTC, com `Z` no final
/// - `startDate` e `endDate` da historic têm que ir no formato
///   `AAAA-MM-DD HH:MM:SS`, também em horário de Brasília
///
/// Brasília é UTC-3 o ano todo (não tem mais horário de verão desde 2019).
///
/// Se eu lesse o horário sem fuso direto, num celular configurado com outro
/// fuso (ou no emulador, que costuma vir em UTC) todo dado ia aparecer como
/// atrasado. Por isso tudo passa por aqui.
library;

/// Diferença de Brasília pro UTC.
const Duration _deslocamentoBrasilia = Duration(hours: -3);

/// Verifica se o texto já termina com fuso (`Z`, `+00:00`, `-0300`...).
final RegExp _temFuso = RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false);

/// Lê um horário que veio da API e devolve no fuso do celular.
///
/// Se o texto não tiver fuso, considero que é de Brasília e coloco `-03:00`
/// no final antes de converter. Devolve `null` se o valor for vazio ou inválido.
DateTime? lerHorarioApi(Object? valor) {
  if (valor is! String) return null;
  var texto = valor.trim();
  if (texto.isEmpty) return null;
  if (!_temFuso.hasMatch(texto)) texto = '$texto-03:00';
  // tryParse devolve null em vez de dar exceção quando o texto é inválido
  return DateTime.tryParse(texto)?.toLocal();
}

/// Faz o caminho contrário: pega um horário qualquer e escreve no formato
/// que a historic espera, em horário de Brasília. Ex.: `2026-11-10 20:35:00`
String formatarParaApi(DateTime instante) {
  final b = instante.toUtc().add(_deslocamentoBrasilia);
  String dois(int n) => n.toString().padLeft(2, '0'); // 5 -> "05"
  return '${b.year.toString().padLeft(4, '0')}-${dois(b.month)}-${dois(b.day)} '
      '${dois(b.hour)}:${dois(b.minute)}:${dois(b.second)}';
}

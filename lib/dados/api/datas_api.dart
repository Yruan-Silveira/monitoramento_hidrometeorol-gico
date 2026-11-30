/// Conversão de horários entre o app e a API.
///
/// - `timestamp` (tags_data) e `ts` (historic) vêm SEM fuso e são de Brasília:
///   `2026-11-10T20:35:00.000`.
/// - `proximaAtualizacaoEm` vem em UTC, com `Z`.
/// - `startDate` e `endDate` da historic vão como `AAAA-MM-DD HH:MM:SS`, em
///   horário de Brasília.
///
/// Brasília está em UTC−3 o ano todo (o horário de verão acabou em 2019).
///
/// Por que isso importa: se o celular estiver em outro fuso (ou o emulador em
/// UTC), ler "20:35" sem fuso faria o app achar que o dado é de outra hora e
/// marcá-lo como atrasado. Aqui tudo é convertido para um instante exato.
library;

/// Diferença de Brasília para o UTC: 3 horas a menos.
const Duration _deslocamentoBrasilia = Duration(hours: -3);

/// Expressão regular que reconhece se o texto JÁ termina com um fuso:
/// `Z` (UTC) ou algo como `+00:00`, `-0300`.
final RegExp _temFuso = RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false);

/// Lê um horário da API. Sem fuso, assume Brasília. Devolve no fuso do
/// aparelho, ou `null` se o valor estiver ausente ou inválido.
///
/// Exemplo: `'2026-11-10T20:35:00.000'` vira `'2026-11-10T20:35:00.000-03:00'`
/// e então é convertido para a hora local do celular.
DateTime? lerHorarioApi(Object? valor) {
  if (valor is! String) return null; // não é texto: não dá para ler
  var texto = valor.trim(); // tira espaços das pontas
  if (texto.isEmpty) return null;
  // Sem fuso no final? Acrescenta o de Brasília.
  if (!_temFuso.hasMatch(texto)) texto = '$texto-03:00';
  // `tryParse` devolve null em vez de lançar erro se o texto for inválido.
  // `toLocal()` converte para o fuso configurado no aparelho.
  return DateTime.tryParse(texto)?.toLocal();
}

/// Formata um instante para `startDate`/`endDate` da consulta historic.
///
/// Caminho inverso do `lerHorarioApi`: pega um instante qualquer, passa para
/// UTC, subtrai 3 h (Brasília) e escreve no formato que a API espera.
/// Exemplo de saída: `2026-11-10 20:35:00`.
String formatarParaApi(DateTime instante) {
  final b = instante.toUtc().add(_deslocamentoBrasilia); // horário de Brasília
  // Função auxiliar: escreve números com 2 dígitos (5 -> "05").
  String dois(int n) => n.toString().padLeft(2, '0');
  return '${b.year.toString().padLeft(4, '0')}-${dois(b.month)}-${dois(b.day)} '
      '${dois(b.hour)}:${dois(b.minute)}:${dois(b.second)}';
}

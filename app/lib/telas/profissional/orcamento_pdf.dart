import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../conclusao/apoio_conclusao.dart' show formatarData, formatarReais;
import '../perfil_publico/meu_link_qr_tela.dart' show linkPublicoProfissional;
import '../profissional_inicio/modelos.dart';

const _corPetroleo = PdfColor.fromInt(0xFF0E3A43);
const _corCreme = PdfColor.fromInt(0xFFF4EEE2);
const _corBorda = PdfColor.fromInt(0xFFD8CFBE);
const _corSecundario = PdfColor.fromInt(0xFF485D5A);
const _corAmbarSuave = PdfColor.fromInt(0xFFF8EBCB);
const _corAmbarTexto = PdfColor.fromInt(0xFF7C5100);

/// Gera um PDF limpo do orçamento enviado pelo profissional, com nome, selo Fundador
/// (quando aplicável), itens, valor, validade e link + QR Code do perfil no rodapé.
Future<Uint8List> gerarPdfOrcamento({
  required DetalheOrcamentoEnviado detalhe,
  required String nomeProfissional,
  String? profissionalId,
  bool fundador = false,
}) async {
  final doc = pw.Document(title: 'Orçamento — ${detalhe.tituloPedido}');
  final idLimpo = (profissionalId ?? '').trim();
  final urlPerfil = idLimpo.isNotEmpty ? linkPublicoProfissional(idLimpo) : 'https://trato.app.br';
  final nomeLimpo =
      nomeProfissional.trim().isEmpty ? 'Profissional Trato' : nomeProfissional.trim();

  final situacaoTexto = switch (detalhe.situacao) {
    'aceito' => 'Aceito pelo cliente',
    'encerrado' => 'Encerrado',
    _ => 'Aguardando cliente',
  };

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(32),
      footer: (context) => pw.Container(
        padding: const pw.EdgeInsets.only(top: 12),
        decoration: const pw.BoxDecoration(
          border: pw.Border(top: pw.BorderSide(color: _corBorda, width: 1)),
        ),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.center,
          children: [
            pw.BarcodeWidget(
              barcode: pw.Barcode.qrCode(),
              data: urlPerfil,
              width: 56,
              height: 56,
            ),
            pw.SizedBox(width: 14),
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                mainAxisSize: pw.MainAxisSize.min,
                children: [
                  pw.Text(
                    'Veja o perfil completo e contrate pelo Trato',
                    style: pw.TextStyle(
                      fontSize: 10,
                      fontWeight: pw.FontWeight.bold,
                      color: _corPetroleo,
                    ),
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    urlPerfil,
                    style: const pw.TextStyle(fontSize: 9, color: _corSecundario),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    'Pagamento protegido, orçamento claro e sem taxa para o cliente.',
                    style: const pw.TextStyle(fontSize: 8, color: _corSecundario),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      build: (context) => [
        // Cabeçalho
        pw.Container(
          padding: const pw.EdgeInsets.all(16),
          decoration: pw.BoxDecoration(
            color: _corPetroleo,
            borderRadius: pw.BorderRadius.circular(8),
          ),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.center,
            children: [
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'TRATO · ORÇAMENTO',
                      style: pw.TextStyle(
                        fontSize: 9,
                        fontWeight: pw.FontWeight.bold,
                        color: _corCreme,
                        letterSpacing: 1.1,
                      ),
                    ),
                    pw.SizedBox(height: 4),
                    pw.Text(
                      nomeLimpo,
                      style: pw.TextStyle(
                        fontSize: 16,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.white,
                      ),
                    ),
                    if (fundador) ...[
                      pw.SizedBox(height: 6),
                      pw.Container(
                        padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: pw.BoxDecoration(
                          color: _corAmbarSuave,
                          borderRadius: pw.BorderRadius.circular(4),
                        ),
                        child: pw.Text(
                          'Fundador',
                          style: pw.TextStyle(
                            fontSize: 9,
                            fontWeight: pw.FontWeight.bold,
                            color: _corAmbarTexto,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    'Valor total',
                    style: const pw.TextStyle(fontSize: 9, color: _corCreme),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    formatarReais(detalhe.valorCentavos),
                    style: pw.TextStyle(
                      fontSize: 18,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColors.white,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        pw.SizedBox(height: 16),

        // Título do pedido e situação
        pw.Text(
          detalhe.tituloPedido,
          style: pw.TextStyle(
            fontSize: 14,
            fontWeight: pw.FontWeight.bold,
            color: _corPetroleo,
          ),
        ),
        pw.SizedBox(height: 4),
        pw.Text(
          '$situacaoTexto · Versão ${detalhe.versao}',
          style: const pw.TextStyle(fontSize: 10, color: _corSecundario),
        ),
        pw.SizedBox(height: 16),

        // Prazos e validade
        _secaoPdf(
          titulo: 'Prazos e validade',
          filhos: [
            if (detalhe.horasDeslocamento != null)
              _linhaPdf('Deslocamento', '${detalhe.horasDeslocamento} h'),
            if (detalhe.horasTrabalhadas != null)
              _linhaPdf('Horas trabalhadas', '${detalhe.horasTrabalhadas} h'),
            if (detalhe.prazoExecucaoDias != null)
              _linhaPdf(
                'Prazo de execução',
                '${detalhe.prazoExecucaoDias} ${detalhe.prazoExecucaoDias == 1 ? 'dia' : 'dias'}',
              ),
            if (detalhe.garantiaDias != null) _linhaPdf('Garantia', '${detalhe.garantiaDias} dias'),
            if (detalhe.validoAte != null)
              _linhaPdf('Válido até', formatarData(detalhe.validoAte!)),
          ],
        ),

        // Itens
        if (detalhe.itens.isNotEmpty) ...[
          pw.SizedBox(height: 14),
          _secaoPdf(
            titulo: 'Itens da proposta',
            filhos: [
              for (final item in detalhe.itens)
                _linhaPdf(
                  '${item.descricao} (${item.quantidade})',
                  formatarReais(item.totalCentavos),
                ),
            ],
          ),
        ],

        // Fora do escopo
        if ((detalhe.foraDoEscopo ?? '').trim().isNotEmpty) ...[
          pw.SizedBox(height: 14),
          _secaoPdf(
            titulo: 'Fora do escopo',
            filhos: [
              pw.Text(
                detalhe.foraDoEscopo!.trim(),
                style: const pw.TextStyle(fontSize: 10, color: _corPetroleo),
              ),
            ],
          ),
        ],

        // Observações
        if ((detalhe.observacoes ?? '').trim().isNotEmpty) ...[
          pw.SizedBox(height: 14),
          _secaoPdf(
            titulo: 'Observações',
            filhos: [
              pw.Text(
                detalhe.observacoes!.trim(),
                style: const pw.TextStyle(fontSize: 10, color: _corPetroleo),
              ),
            ],
          ),
        ],
      ],
    ),
  );

  return doc.save();
}

pw.Widget _secaoPdf({required String titulo, required List<pw.Widget> filhos}) {
  return pw.Container(
    padding: const pw.EdgeInsets.all(12),
    decoration: pw.BoxDecoration(
      border: pw.Border.all(color: _corBorda, width: 0.8),
      borderRadius: pw.BorderRadius.circular(6),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(
          titulo,
          style: pw.TextStyle(
            fontSize: 11,
            fontWeight: pw.FontWeight.bold,
            color: _corPetroleo,
          ),
        ),
        pw.SizedBox(height: 8),
        ...filhos,
      ],
    ),
  );
}

pw.Widget _linhaPdf(String rotulo, String valor) {
  return pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 4),
    child: pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Expanded(
          child: pw.Text(rotulo, style: const pw.TextStyle(fontSize: 10, color: _corSecundario)),
        ),
        pw.SizedBox(width: 8),
        pw.Text(
          valor,
          style: pw.TextStyle(
            fontSize: 10,
            fontWeight: pw.FontWeight.bold,
            color: _corPetroleo,
          ),
        ),
      ],
    ),
  );
}

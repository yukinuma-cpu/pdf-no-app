# Builds the synthetic Word document of the render corpus with Microsoft Word
# (Windows, COM automation) and, with -ExportPdf, exports it to PDF. Body text
# uses Noto Sans JP (OFL); equations use Cambria Math, Word's math font.
# The .docx is also the source of the Google Docs fixture.
#
#   pwsh make_word_fixture.ps1 -OutDir <dir> -ImageDir <dir with art_alpha.png, art_rgb.jpg> [-ExportPdf]
#
# Word and Excel lay pages out through the default printer: it must answer
# (Microsoft Print to PDF does), or the export waits indefinitely.
param(
  [Parameter(Mandatory)] [string] $OutDir,
  [Parameter(Mandatory)] [string] $ImageDir,
  [switch] $ExportPdf
)
$ErrorActionPreference = 'Stop'
$font = 'Noto Sans JP'
$docx = Join-Path $OutDir 'word_table_math.docx'
$pdf = Join-Path $OutDir 'word_table_math.pdf'

$word = New-Object -ComObject Word.Application
$word.Visible = $false
$word.DisplayAlerts = 0
try {
  $doc = $word.Documents.Add()
  $doc.Content.Font.Name = $font
  $doc.Content.Font.Size = 10.5
  $doc.Styles.Item(-1).Font.Name = $font   # wdStyleNormal
  $ps = $doc.PageSetup
  $ps.PageWidth = 595.3; $ps.PageHeight = 841.9   # A4
  $ps.TopMargin = 50; $ps.BottomMargin = 50; $ps.LeftMargin = 54; $ps.RightMargin = 54

  # Appends a paragraph and returns it (the one holding the text, not the
  # empty paragraph that follows).
  function Add-Para([string] $text, [double] $size = 10.5, [bool] $bold = $false, [int] $align = 0) {
    $start = $doc.Content.End - 1
    $r = $doc.Range($start, $start)
    $r.InsertAfter($text)
    $r.InsertParagraphAfter()
    $para = $doc.Range($start, $start).Paragraphs.Item(1)
    $para.Range.Font.Name = $font; $para.Range.Font.Size = $size; $para.Range.Font.Bold = [int]$bold
    $para.Alignment = $align
    return $para
  }
  # The empty last paragraph, where the next block goes.
  function End-Range { $end = $doc.Content.End - 1; return $doc.Range($end, $end) }
  $doc.Content.Text = ''
  [void](Add-Para '描画検証用の合成文書（Word）Render test document' 16 $true 1)
  $p = Add-Para ('本文の両端揃え：この段落は日本語と English text を混在させ、行の折り返しと字間調整を確認する。' +
    '数字 0123456789、記号（）「」・、。を含む。The quick brown fox jumps over the lazy dog.') 10.5 $false 3
  # Highlight, shading, underline styles, strike-through on parts of a paragraph.
  $p = Add-Para '蛍光ペン　網掛け段落　二重下線　波線下線　取り消し線　白抜き文字' 10.5
  $r = $p.Range
  $doc.Range($r.Start, $r.Start + 4).HighlightColorIndex = 7          # yellow
  $doc.Range($r.Start + 5, $r.Start + 9).Font.Shading.BackgroundPatternColor = 0xD9D9D9
  $doc.Range($r.Start + 10, $r.Start + 14).Font.Underline = 3          # double
  $doc.Range($r.Start + 15, $r.Start + 19).Font.Underline = 11         # wavy
  $doc.Range($r.Start + 20, $r.Start + 25).Font.StrikeThrough = $true
  $w = $doc.Range($r.Start + 26, $r.Start + 30); $w.Font.Color = 0xFFFFFF; $w.Shading.BackgroundPatternColor = 0x7F3F00
  $p = Add-Para '段落罫線と背景色：枠線付きの注意書きブロック。' 10.5
  $p.Shading.BackgroundPatternColor = 0xE6F0FF
  foreach ($b in -1, -2, -3, -4) { $p.Borders.Item($b).LineStyle = 1; $p.Borders.Item($b).LineWidth = 12; $p.Borders.Item($b).Color = 0x2F5597 }

  # ---------------- Table: merged cells, shading, border styles, alignment, diagonal, vertical text
  [void](Add-Para '表：セル結合・罫線の種類・塗りつぶし・配置' 12 $true)
  $t = $doc.Tables.Add((End-Range), 6, 5)
  $t.Range.Font.Name = $font; $t.Range.Font.Size = 9.5
  $t.Borders.Enable = $true
  $vals = @(
    @('区分', '第1四半期', '第2四半期', '第3四半期', '合計'),
    @('東日本', '1,250', '1,380', '990', '3,620'),
    @('西日本', '830', '910', '705', '2,445'),
    @('海外', '120', '95', '150', '365'),
    @('合計', '2,200', '2,385', '1,845', '6,430'),
    @('備考', '結合セル（横3列）：右寄せ・下揃え', '', '', '注')
  )
  for ($i = 0; $i -lt 6; $i++) { for ($j = 0; $j -lt 5; $j++) { $t.Cell($i + 1, $j + 1).Range.Text = $vals[$i][$j] } }
  $t.Rows.Item(1).Shading.BackgroundPatternColor = 0x6B3A1F
  $t.Rows.Item(1).Range.Font.Color = 0xFFFFFF; $t.Rows.Item(1).Range.Font.Bold = $true
  $t.Rows.Item(1).Range.ParagraphFormat.Alignment = 1
  for ($i = 2; $i -le 5; $i++) { for ($j = 2; $j -le 5; $j++) { $t.Cell($i, $j).Range.ParagraphFormat.Alignment = 2 } }
  $t.Rows.Item(3).Shading.BackgroundPatternColor = 0xF2F2F2
  $t.Rows.Item(5).Range.Font.Bold = $true
  $t.Rows.Item(5).Borders.Item(-1).LineStyle = 7       # wdLineStyleDouble on top
  $t.Rows.Item(5).Borders.Item(-1).LineWidth = 6
  $t.Borders.Item(-1).LineWidth = 18; $t.Borders.Item(-2).LineWidth = 18   # thick outside
  $t.Borders.Item(-3).LineWidth = 18; $t.Borders.Item(-4).LineWidth = 18
  $t.Cell(4, 1).Borders.Item(-7).LineStyle = 1            # diagonal down
  $t.Cell(2, 5).Shading.BackgroundPatternColor = 0x99FFFF
  $t.Cell(3, 5).Borders.Item(-3).LineStyle = 3            # dashed bottom
  $t.Cell(4, 5).Borders.Item(-3).LineStyle = 2            # dotted bottom
  $t.Rows.Item(6).Height = 40
  $t.Cell(6, 2).Merge($t.Cell(6, 4))
  $t.Cell(6, 2).VerticalAlignment = 3; $t.Cell(6, 2).Range.ParagraphFormat.Alignment = 2
  $t.Cell(6, 1).VerticalAlignment = 1
  $t.Cell(6, 3).Range.Orientation = 1                     # vertical text (wdTextOrientationDownward)
  # Vertical merge in a second, smaller table
  [void](Add-Para '' 6)
  $t2 = $doc.Tables.Add((End-Range), 3, 4)
  $t2.Range.Font.Name = $font; $t2.Range.Font.Size = 9.5; $t2.Borders.Enable = $true
  $t2.Cell(1, 1).Merge($t2.Cell(3, 1)); $t2.Cell(1, 1).Range.Text = '縦結合'; $t2.Cell(1, 1).VerticalAlignment = 1
  $t2.Cell(1, 1).Shading.BackgroundPatternColor = 0xE0FFE0
  $t2.Cell(1, 2).Merge($t2.Cell(2, 3)); $t2.Cell(1, 2).Range.Text = '2×2 結合（中央）'
  $t2.Cell(1, 2).VerticalAlignment = 1; $t2.Cell(1, 2).Range.ParagraphFormat.Alignment = 1
  $t2.Cell(1, 2).Shading.Texture = 25                      # 25% pattern shading
  $t2.Cell(1, 3).Range.Text = '右上'

  # ---------------- Equations (OMML, built up from the linear format)
  [void](Add-Para '数式' 12 $true)
  foreach ($eq in @(
      'x=(-b±√(b^2-4ac))/2a',
      '∫_0^∞ e^(-x^2) dx=√π/2',
      '∑_(k=1)^n k^2=n(n+1)(2n+1)/6',
      'A=[■(a&b@c&d)]  ,  f(x)={■(x^2&x≥0@-x&x<0)┤'
    )) {
    $r = End-Range
    $r.Text = $eq
    $math = $doc.OMaths.Add($r)
    $math.OMaths.Item(1).BuildUp()
    $doc.Content.InsertParagraphAfter()
  }

  # ---------------- Chart, images (alpha, cropped, rotated), shapes (transparency, gradient)
  [void](Add-Para 'グラフ・画像・図形' 12 $true)
  $chartRange = End-Range
  $chartShape = $doc.InlineShapes.AddChart2(201, 51, $chartRange)
  $chart = $chartShape.Chart
  $chartShape.Width = 300; $chartShape.Height = 180
  $chart.HasTitle = $true; $chart.ChartTitle.Text = '四半期別（集合縦棒）'
  $chart.ChartArea.Format.TextFrame2.TextRange.Font.Name = $font
  $chart.ChartData.Workbook.Close()
  $doc.Content.InsertParagraphAfter()

  $r = End-Range
  $png = $doc.InlineShapes.AddPicture((Join-Path $ImageDir 'art_alpha.png'), $false, $true, $r)
  $png.Width = 150; $png.Height = 100
  $r = End-Range; $r.InsertAfter('  ')
  $r = End-Range
  $jpg = $doc.InlineShapes.AddPicture((Join-Path $ImageDir 'art_rgb.jpg'), $false, $true, $r)
  $jpg.Width = 150; $jpg.Height = 100
  $jpg.PictureFormat.CropLeft = 30; $jpg.PictureFormat.CropTop = 15; $jpg.PictureFormat.CropBottom = 10
  $doc.Content.InsertParagraphAfter()

  # Floating shapes, positioned on page 2 relative to the margin.
  $anchor = End-Range
  $anchor.InsertBreak(7)   # page break
  [void](Add-Para '重なりと透明度：半透明の図形が下の文字と図形に重なる。重なりの下の文字が透けて見えることを確認する。' 11)
  $anchor = $doc.Paragraphs.Last.Range
  $o = $doc.Shapes.AddShape(9, 20, 80, 160, 110, $anchor); $o.Fill.ForeColor.RGB = 0xC07020; $o.Line.Visible = 0
  $o.RelativeHorizontalPosition = 0; $o.RelativeVerticalPosition = 0
  $q = $doc.Shapes.AddShape(1, 100, 30, 200, 120, $anchor); $q.Fill.ForeColor.RGB = 0x2020E0; $q.Fill.Transparency = 0.5
  $q.RelativeHorizontalPosition = 0; $q.RelativeVerticalPosition = 0; $q.WrapFormat.Type = 3   # in front of text
  $q.Line.Weight = 2; $q.Line.ForeColor.RGB = 0x000000
  $g = $doc.Shapes.AddShape(5, 320, 40, 150, 90, $anchor); $g.Fill.TwoColorGradient(1, 1)
  $g.Fill.ForeColor.RGB = 0x00C0FF; $g.Fill.BackColor.RGB = 0x8000A0
  $g.RelativeHorizontalPosition = 0; $g.RelativeVerticalPosition = 0
  $g.TextFrame.TextRange.Text = 'グラデーション'; $g.TextFrame.TextRange.Font.Name = $font; $g.TextFrame.TextRange.Font.Color = 0xFFFFFF
  $tb = $doc.Shapes.AddTextbox(1, 20, 220, 220, 70, $anchor)
  $tb.RelativeHorizontalPosition = 0; $tb.RelativeVerticalPosition = 0
  $tb.TextFrame.TextRange.Text = 'テキストボックス：枠線は破線、背景は薄い黄色。'
  $tb.TextFrame.TextRange.Font.Name = $font; $tb.TextFrame.TextRange.Font.Size = 10
  $tb.Fill.ForeColor.RGB = 0xCCFFFF; $tb.Line.DashStyle = 4; $tb.Line.Weight = 1.5
  $rot = $doc.Shapes.AddPicture((Join-Path $ImageDir 'art_rgb.jpg'), $false, $true, 280, 200, 150, 100, $anchor)
  $rot.RelativeHorizontalPosition = 0; $rot.RelativeVerticalPosition = 0
  $rot.Rotation = 15
  $ln = $doc.Shapes.AddLine(20, 320, 460, 330, $anchor); $ln.Line.Weight = 2.5; $ln.Line.DashStyle = 7; $ln.Line.EndArrowheadStyle = 2
  $ln.RelativeHorizontalPosition = 0; $ln.RelativeVerticalPosition = 0

  # Header and footer with page numbers
  $sec = $doc.Sections.Item(1)
  $sec.Headers.Item(1).Range.Text = 'pdf-no-app render corpus — Word'
  $sec.Headers.Item(1).Range.Font.Name = $font; $sec.Headers.Item(1).Range.Font.Size = 8
  [void]$sec.Footers.Item(1).PageNumbers.Add(1, $true)

  $doc.SaveAs2($docx, 16)
  if ($ExportPdf) {
    # IncludeDocProps = false: no author or other document properties in the PDF.
    $doc.ExportAsFixedFormat($pdf, 17, $false, 0, 0, 1, 1, 0, $false, $true, 1, $true, $true, $false)
    "word: $pdf"
  }
  $doc.Close(0)
  "word: $docx"
} finally {
  $word.Quit(0)
  [void][Runtime.InteropServices.Marshal]::ReleaseComObject($word)
}

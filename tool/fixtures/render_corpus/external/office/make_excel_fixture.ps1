# Builds the synthetic Excel workbook of the render corpus and exports it to PDF
# with Microsoft Excel (Windows, COM automation). Text uses Noto Sans JP (OFL).
# The .xlsx is also the source of the Google Sheets fixture.
#
#   pwsh make_excel_fixture.ps1 -OutDir <dir> -ImageDir <dir with art_alpha.png, art_rgb.jpg>
param(
  [Parameter(Mandatory)] [string] $OutDir,
  [Parameter(Mandatory)] [string] $ImageDir
)
$ErrorActionPreference = 'Stop'

# PowerShell's COM binder keeps the argument type of the first call at a call
# site, so text and numbers are assigned from separate statements.
# Number formats with a colour: English codes, or the Japanese UI's local ones.
function Set-NumberFormat($range, $format) {
  try { $range.NumberFormat = $format } catch { $range.NumberFormatLocal = $format.Replace('[Red]', '[赤]') }
}
$yen = '"¥"#,##0;[Red]("¥"#,##0)'
$pct = '0.0%;[Red]-0.0%'

function Set-Cell($cell, $value) {
  if ($value -is [string]) { $cell.Value2 = $value } else { $cell.Value2 = [double]$value }
}
$font = 'Noto Sans JP'
$xlsx = Join-Path $OutDir 'excel_grid_chart.xlsx'
$pdf = Join-Path $OutDir 'excel_grid_chart.pdf'

$xl = New-Object -ComObject Excel.Application
$xl.Visible = $false
$xl.DisplayAlerts = $false
try {
  $wb = $xl.Workbooks.Add()
  # The built-in Normal style (named after the UI language, e.g. 標準).
  $normal = $wb.Styles | Where-Object { $_.BuiltIn -and $_.NameLocal -in 'Normal', '標準' } | Select-Object -First 1
  $normal.Font.Name = $font
  $normal.Font.Size = 10
  while ($wb.Worksheets.Count -lt 2) { [void]$wb.Worksheets.Add([Type]::Missing, $wb.Worksheets.Item($wb.Worksheets.Count)) }

  # ---------------- Sheet 1: grid (borders, fills, merges, alignment, clipping)
  $ws = $wb.Worksheets.Item(1)
  $ws.Name = 'Grid'
  # Everything stays within the default A4 portrait margins (~440 pt wide), so the
  $ws.Rows.RowHeight = 20

  $t = $ws.Range('A1:H1'); $t.Merge(); $t.Value2 = '月次レポート（合成データ）Monthly report'
  $t.Interior.Color = 0x6B3A1F   # BGR: dark blue
  $t.Font.Color = 0xFFFFFF; $t.Font.Bold = $true; $t.Font.Size = 14
  $t.HorizontalAlignment = -4108; $t.VerticalAlignment = -4108
  $ws.Rows.Item(1).RowHeight = 30

  # Header row with fills
  $hdr = @('区分', '1月', '2月', '3月', '合計', '前年比', '状態', '備考')
  for ($i = 0; $i -lt 8; $i++) { $ws.Cells.Item(3, $i + 1).Value2 = $hdr[$i] }
  $h = $ws.Range('A3:H3'); $h.Interior.Color = 0xF2E6D9; $h.Font.Bold = $true; $h.HorizontalAlignment = -4108
  $h.Borders.Item(9).LineStyle = 1; $h.Borders.Item(9).Weight = 4   # thick bottom

  # Data with formulas and number formats
  $rows = @(
    @('売上', 1250000, 1380000, 990000),
    @('原価', -830000, -910000, -705000),
    @('広告費', -120000, -95000, -150000),
    @('その他', 45000, -12000, 8000)
  )
  for ($r = 0; $r -lt $rows.Count; $r++) {
    $row = 4 + $r
    for ($c = 0; $c -lt 4; $c++) { Set-Cell $ws.Cells.Item($row, $c + 1) $rows[$r][$c] }
    $ws.Cells.Item($row, 5).Formula = "=SUM(B${row}:D${row})"
    $ws.Cells.Item($row, 6).Formula = "=IFERROR(D${row}/B${row}-1,0)"
  }
  Set-NumberFormat $ws.Range('B4:E7') $yen
  Set-NumberFormat $ws.Range('F4:F7') $pct
  $ws.Range('A8').Value2 = '合計'
  foreach ($c in 2..5) { $col = [char](64 + $c); $ws.Cells.Item(8, $c).Formula = "=SUM(${col}4:${col}7)" }
  Set-NumberFormat $ws.Range('B8:E8') $yen
  $tot = $ws.Range('A8:H8'); $tot.Font.Bold = $true; $tot.Borders.Item(8).LineStyle = -4119   # double top
  $grid = $ws.Range('A3:H8')
  foreach ($b in 7, 8, 9, 10) { $grid.Borders.Item($b).Weight = -4138 }   # medium outline
  foreach ($b in 11, 12) { $grid.Borders.Item($b).LineStyle = 1; $grid.Borders.Item($b).Weight = 2 }

  # Conditional formatting: data bars, colour scale, icon set
  [void]$ws.Range('E4:E7').FormatConditions.AddDatabar()
  [void]$ws.Range('F4:F7').FormatConditions.AddColorScale(3)
  for ($r = 4; $r -le 7; $r++) { $ws.Cells.Item($r, 7).Formula = "=F$r" }
  $ws.Range('G4:G7').NumberFormat = '0%'
  [void]$ws.Range('G4:G7').FormatConditions.AddIconSetCondition()

  # Clipping: long text next to a filled cell is clipped; next to an empty cell it overflows
  $ws.Range('H4').Value2 = '右隣が空のため、このテキストは列幅を越えて表示される'
  $ws.Range('A10').Value2 = 'このセルの文字は右隣に値があるので切り取られる（クリッピング）'
  $ws.Range('B10').Value2 = '隣'
  $ws.Range('B10').Interior.Color = 0xCCFFFF

  # Merged cells and alignment
  $m1 = $ws.Range('A12:B13'); $m1.Merge(); $m1.Value2 = '結合（2×2）中央'
  $m1.HorizontalAlignment = -4108; $m1.VerticalAlignment = -4108; $m1.Interior.Color = 0xDDEEFF
  $m2 = $ws.Range('C12:C15'); $m2.Merge(); $m2.Value2 = '縦書き'
  $m2.Orientation = -4166; $m2.HorizontalAlignment = -4108; $m2.VerticalAlignment = -4108   # xlVertical
  $m2.Interior.Color = 0xE0FFE0
  $m3 = $ws.Range('D12:F12'); $m3.Merge(); $m3.Value2 = '横方向に3列結合（右寄せ）'; $m3.HorizontalAlignment = -4152
  $ws.Range('D13').Value2 = '上'; $ws.Range('D13').VerticalAlignment = -4160
  $ws.Range('E13').Value2 = '中'; $ws.Range('E13').VerticalAlignment = -4108
  $ws.Range('F13').Value2 = '下'; $ws.Range('F13').VerticalAlignment = -4107
  $ws.Rows.Item(13).RowHeight = 40
  $ws.Range('D14').Value2 = '45度回転'; $ws.Range('D14').Orientation = 45
  $ws.Range('E14:F15').Merge(); $ws.Range('E14').Value2 = '折り返し表示の長い文章です。セル幅で自動的に改行されます。'
  $ws.Range('E14').WrapText = $true; $ws.Range('E14').VerticalAlignment = -4160
  $ws.Rows.Item(14).RowHeight = 44
  $ws.Range('A12:F15').Borders.LineStyle = 1

  # Border sampler (one style per cell) and pattern/gradient fills
  $styles = @(@(1, 1, '極細'), @(1, 2, '細'), @(1, -4138, '中'), @(1, 4, '太'), @(-4115, 2, '破線'), @(-4118, 2, '点線'), @(-4119, 4, '二重'), @(4, 2, '一点鎖線'))
  for ($i = 0; $i -lt $styles.Count; $i++) {
    $cell = $ws.Cells.Item(17, $i + 1)
    $cell.Value2 = $styles[$i][2]; $cell.HorizontalAlignment = -4108
    foreach ($b in 7, 8, 9, 10) { $cell.Borders.Item($b).LineStyle = $styles[$i][0]; $cell.Borders.Item($b).Weight = $styles[$i][1] }
  }
  $ws.Rows.Item(17).RowHeight = 26
  $pats = @(@(-4125, '50%灰'), @(9, '市松'), @(16, '格子'), @(-4121, '横縞'), @(-4166, '縦縞'))
  for ($i = 0; $i -lt $pats.Count; $i++) {
    $cell = $ws.Cells.Item(19, $i + 1)
    $cell.Interior.Pattern = $pats[$i][0]; $cell.Interior.PatternColor = 0x8B4513; $cell.Interior.Color = 0xFFFFFF
    $cell.Value2 = $pats[$i][1]
  }
  $g = $ws.Cells.Item(19, 7); $g.Interior.Pattern = 4000   # linear gradient
  $g.Interior.Gradient.Degree = 0
  $g.Interior.Gradient.ColorStops.Clear()
  $g.Interior.Gradient.ColorStops.Add(0).Color = 0xFF0000
  $g.Interior.Gradient.ColorStops.Add(1).Color = 0x00FFFF
  $g.Value2 = 'グラデ'
  $d = $ws.Cells.Item(19, 8); $d.Borders.Item(5).LineStyle = 1; $d.Borders.Item(6).LineStyle = 1; $d.Value2 = '斜線'
  $ws.Rows.Item(19).RowHeight = 30

  # Shapes: transparency, gradient, picture with alpha, cropped picture
  $top = $ws.Rows.Item(21).Top
  $o = $ws.Shapes.AddShape(9, 10, $top + 10, 100, 75); $o.Fill.ForeColor.RGB = 0xC07020; $o.Line.Visible = 0
  $r = $ws.Shapes.AddShape(1, 55, $top + 40, 110, 60); $r.Fill.ForeColor.RGB = 0x2020E0; $r.Fill.Transparency = 0.5
  $r.Line.ForeColor.RGB = 0x000000; $r.Line.Weight = 1.5
  $r.TextFrame2.TextRange.Text = '半透明 50%'; $r.TextFrame2.TextRange.Font.Name = $font; $r.TextFrame2.TextRange.Font.Size = 10
  $s = $ws.Shapes.AddShape(92, 180, $top + 10, 80, 80); $s.Fill.TwoColorGradient(1, 1)
  $s.Fill.ForeColor.RGB = 0x00C0FF; $s.Fill.BackColor.RGB = 0x8000A0; $s.Line.DashStyle = 4; $s.Line.Weight = 2
  $ln = $ws.Shapes.AddLine(10, $top + 110, 260, $top + 122); $ln.Line.Weight = 2; $ln.Line.EndArrowheadStyle = 2; $ln.Line.DashStyle = 7
  $p = $ws.Shapes.AddPicture((Join-Path $ImageDir 'art_alpha.png'), 0, -1, 280, $top + 5, 150, 100)
  $c = $ws.Shapes.AddPicture((Join-Path $ImageDir 'art_rgb.jpg'), 0, -1, 290, $top + 120, 140, 95)
  $c.PictureFormat.CropLeft = 40; $c.PictureFormat.CropTop = 20; $c.PictureFormat.CropRight = 30
  $c.Rotation = 8

  # ---------------- Sheet 2: charts
  $cs = $wb.Worksheets.Item(2)
  $cs.Name = 'Charts'
  $cs.Range('A1:E1').Value2 = @('月', '東京', '大阪', '名古屋', '福岡')
  $data = @(
    @('1月', 120, 95, 60, 40), @('2月', 135, 88, 72, 45), @('3月', 150, 110, 65, 52),
    @('4月', 142, 125, 80, 61), @('5月', 168, 118, 91, 58), @('6月', 175, 132, 88, 70)
  )
  for ($i = 0; $i -lt $data.Count; $i++) { for ($j = 0; $j -lt 5; $j++) { Set-Cell $cs.Cells.Item($i + 2, $j + 1) $data[$i][$j] } }
  $src = $cs.Range('A1:E7')
  $src.Borders.LineStyle = 1

  function Set-ChartFont($chart) {
    $chart.ChartArea.Format.TextFrame2.TextRange.Font.Name = $font
    $chart.ChartArea.Format.TextFrame2.TextRange.Font.Size = 9
  }
  $col = $cs.Shapes.AddChart2(201, 51, 0, 110, 215, 190).Chart
  $col.SetSourceData($src); $col.HasTitle = $true; $col.ChartTitle.Text = '集合縦棒（凡例・目盛線・ラベル）'
  $col.SeriesCollection(1).HasDataLabels = $true
  $col.Axes(1).HasTitle = $true; $col.Axes(1).AxisTitle.Text = '月'
  $col.Axes(2).HasTitle = $true; $col.Axes(2).AxisTitle.Text = '件数'
  $col.Axes(2).HasMinorGridlines = $true
  Set-ChartFont $col

  $line = $cs.Shapes.AddChart2(227, 65, 225, 110, 215, 190).Chart
  $line.SetSourceData($src); $line.HasTitle = $true; $line.ChartTitle.Text = '折れ線（マーカー・平滑線）'
  $line.SeriesCollection(2).Smooth = $true
  $line.SeriesCollection(3).Format.Line.DashStyle = 4
  Set-ChartFont $line

  $pie = $cs.Shapes.AddChart2(251, 5, 0, 310, 215, 200).Chart
  $pie.SetSourceData($cs.Range('A1:B7')); $pie.HasTitle = $true; $pie.ChartTitle.Text = '円（切り出し・割合ラベル）'
  $pie.SeriesCollection(1).Points(3).Explosion = 18
  $pie.SeriesCollection(1).HasDataLabels = $true
  $pie.SeriesCollection(1).DataLabels().ShowPercentage = $true
  $pie.SeriesCollection(1).DataLabels().ShowValue = $false
  Set-ChartFont $pie

  $area = $cs.Shapes.AddChart2(276, 1, 225, 310, 215, 200).Chart
  $area.SetSourceData($src); $area.HasTitle = $true; $area.ChartTitle.Text = '面（系列ごとに半透明）'
  for ($k = 1; $k -le 4; $k++) { $area.SeriesCollection($k).Format.Fill.Transparency = 0.45 }
  $area.PlotArea.Format.Fill.TwoColorGradient(1, 1)
  $area.PlotArea.Format.Fill.ForeColor.RGB = 0xFFFFFF; $area.PlotArea.Format.Fill.BackColor.RGB = 0xF0E0D0
  Set-ChartFont $area

  $sc = $cs.Shapes.AddChart2(240, 72, 0, 520, 440, 170).Chart
  $sc.SetSourceData($cs.Range('B1:C7')); $sc.HasTitle = $true; $sc.ChartTitle.Text = '散布図（平滑線）・対数目盛'
  $sc.Axes(2).ScaleType = -4133
  Set-ChartFont $sc

  # Best effort: page setup needs a printer driver that answers (not always the case).
  foreach ($sheet in $ws, $cs) {
    try {
      $ps = $sheet.PageSetup
      $ps.PaperSize = 9; $ps.Orientation = 1; $ps.CenterHorizontally = $true; $ps.CenterFooter = '&P / &N'
    } catch { Write-Warning "page setup skipped: $($_.Exception.Message)" }
  }
  $wb.SaveAs($xlsx, 51)
  # IncludeDocProperties = false: no author or other document properties in the PDF.
  $wb.ExportAsFixedFormat(0, $pdf, 0, $false, $false)
  $wb.Close($false)
  "excel: $pdf"
} finally {
  $xl.Quit()
  [void][Runtime.InteropServices.Marshal]::ReleaseComObject($xl)
}

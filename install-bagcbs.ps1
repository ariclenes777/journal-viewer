# Acrescenta o campo "CBS (cofre)" ao ecra Consultar barcode do journal-viewer.
# Correr na pasta do projeto:  powershell -ExecutionPolicy Bypass -File .\install-bagcbs.ps1
# Faz copia de seguranca de server.ps1 e public\barcode.html antes de alterar.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$srv  = Join-Path $root 'server.ps1'
$page = Join-Path $root 'public\barcode.html'
foreach ($f in @($srv, $page, (Join-Path $root 'public\bagcbs.js'), (Join-Path $root 'sql\bagcbs.sql'))) {
  if (-not (Test-Path $f)) { Write-Host "Ficheiro em falta: $f" -ForegroundColor Red; exit 1 }
}
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

$s = [IO.File]::ReadAllText($srv, [Text.Encoding]::UTF8)
if ($s -match 'Handle-BagCbs') { Write-Host 'server.ps1 ja tem esta funcionalidade.' -ForegroundColor Yellow }
else {
  $anchorFn    = '$listener = New-Object System.Net.HttpListener'
  $anchorRoute = "elseif (`$path -eq '/barcode')"
  if (-not $s.Contains($anchorFn) -or -not $s.Contains($anchorRoute) -or -not $s.Contains('function Read-Set') -or -not $s.Contains('function Send-Bytes')) {
    Write-Host 'Nao encontrei os pontos de insercao no server.ps1. Nada foi alterado. Envia o server.ps1 ao Claude.' -ForegroundColor Red; exit 1
  }
  $fn = @'
function Handle-BagCbs($ctx) {
  $raw = Get-Qs $ctx 'codes'
  $codes = @($raw -split '[\s,;]+' | Where-Object { $_ -ne '' } | Select-Object -Unique)
  if ($codes.Count -eq 0) { Send-Error $ctx 'Indica pelo menos um barcode.' 400; return }
  if ($codes.Count -gt 100) { Send-Error $ctx 'Maximo de 100 barcodes por consulta.' 400; return }
  foreach ($c in $codes) {
    if ($c -notmatch '^[A-Za-z0-9_.-]{1,60}$') { Send-Error $ctx ('Barcode invalido: ' + $c) 400; return }
  }
  $sql = Get-Content (Join-Path $root 'sql\bagcbs.sql') -Raw -Encoding UTF8
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 60
    $cmd.CommandText = $sql
    $pp = $cmd.Parameters.Add('@barcodes', [System.Data.SqlDbType]::VarChar, 4000); $pp.Value = ($codes -join ',')
    $r = $cmd.ExecuteReader()
    $set = Read-Set $r 5000
    $r.Close()
  } finally { $conn.Close() }
  Send-Json $ctx $set
}

'@
  $route = "elseif (`$path -eq '/bagcbs.js') { Send-Bytes `$ctx ([IO.File]::ReadAllBytes((Join-Path `$root 'public\bagcbs.js'))) 'text/javascript; charset=utf-8' }`r`n    elseif (`$path -eq '/api/bagcbs') { Handle-BagCbs `$ctx }`r`n    "
  Copy-Item $srv "$srv.bak-$stamp"
  $i = $s.IndexOf($anchorFn); $s = $s.Substring(0, $i) + $fn + $s.Substring($i)
  $i = $s.IndexOf($anchorRoute); $s = $s.Substring(0, $i) + $route + $s.Substring($i)
  [IO.File]::WriteAllText($srv, $s, (New-Object System.Text.UTF8Encoding $true))
  Write-Host "server.ps1 atualizado (copia: server.ps1.bak-$stamp)" -ForegroundColor Green
}

$h = [IO.File]::ReadAllText($page, [Text.Encoding]::UTF8)
if ($h -match 'bagcbs\.js') { Write-Host 'barcode.html ja carrega o bagcbs.js.' -ForegroundColor Yellow }
else {
  $i = $h.LastIndexOf('</body>')
  if ($i -lt 0) { Write-Host 'Nao encontrei </body> no barcode.html. Nada foi alterado na pagina.' -ForegroundColor Red; exit 1 }
  Copy-Item $page "$page.bak-$stamp"
  $h = $h.Substring(0, $i) + '<script src="/bagcbs.js"></script>' + "`r`n" + $h.Substring($i)
  [IO.File]::WriteAllText($page, $h, (New-Object System.Text.UTF8Encoding $false))
  Write-Host 'barcode.html atualizado.' -ForegroundColor Green
}
Write-Host 'Feito. Fecha a janela do servidor, corre o start.bat e atualiza o browser com Ctrl+F5.' -ForegroundColor Cyan

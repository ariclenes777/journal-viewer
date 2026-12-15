# Instala o ecra "Reconciliacao de deposito" no journal-viewer.
# Correr na pasta do projeto:  powershell -ExecutionPolicy Bypass -File .\install-deposit.ps1
# Faz copia de seguranca de server.ps1 e public\home.html antes de alterar.
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$srv  = Join-Path $root 'server.ps1'
$homeFile = Join-Path $root 'public\home.html'
foreach ($f in @($srv, $homeFile, (Join-Path $root 'public\deposit.html'), (Join-Path $root 'sql\deposit.sql'))) {
  if (-not (Test-Path $f)) { Write-Host "Ficheiro em falta: $f" -ForegroundColor Red; exit 1 }
}

$s = [IO.File]::ReadAllText($srv, [Text.Encoding]::UTF8)
if ($s -match 'Handle-Deposit') { Write-Host 'server.ps1 ja tem o ecra de deposito. Nada a fazer no servidor.' -ForegroundColor Yellow }
else {
  $anchorFn    = '$listener = New-Object System.Net.HttpListener'
  $anchorRoute = "elseif (`$path -eq '/barcode')"
  if (-not $s.Contains($anchorFn) -or -not $s.Contains($anchorRoute) -or -not $s.Contains('function Read-Set')) {
    Write-Host 'Nao encontrei os pontos de insercao no server.ps1. Nada foi alterado. Envia o server.ps1 ao Claude.' -ForegroundColor Red; exit 1
  }
  $fn = @'
function Handle-Deposit($ctx) {
  $ref = (Get-Qs $ctx 'ref')
  if ($ref) { $ref = $ref.Trim() }
  if (-not $ref) { Send-Error $ctx 'Indica a referencia do deposito.' 400; return }
  if ($ref -notmatch '^[A-Za-z0-9_.-]{1,30}$') { Send-Error $ctx ('Referencia invalida: ' + $ref) 400; return }
  $sql = Get-Content (Join-Path $root 'sql\deposit.sql') -Raw -Encoding UTF8
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 120
    $cmd.CommandText = $sql
    $pp = $cmd.Parameters.Add('@ref', [System.Data.SqlDbType]::VarChar, 30); $pp.Value = $ref
    $r = $cmd.ExecuteReader()
    $s1 = Read-Set $r 50
    [void]$r.NextResult(); $s2 = Read-Set $r 10000
    [void]$r.NextResult(); $s3 = Read-Set $r 20000
    [void]$r.NextResult(); $s4 = Read-Set $r 20000
    [void]$r.NextResult(); $s5 = Read-Set $r 40000
    $r.Close()
  } finally { $conn.Close() }
  Send-Json $ctx ('{"ref":' + (JStr $ref) + ',"deposit":' + $s1 + ',"containers":' + $s2 + ',"units":' + $s3 + ',"receiving":' + $s4 + ',"txncat":' + $s5 + '}')
}

'@
  $route = "elseif (`$path -eq '/deposit') { Send-File `$ctx 'public\deposit.html' }`r`n    elseif (`$path -eq '/api/deposit') { Handle-Deposit `$ctx }`r`n    "
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  Copy-Item $srv "$srv.bak-$stamp"
  $i = $s.IndexOf($anchorFn); $s = $s.Substring(0, $i) + $fn + $s.Substring($i)
  $i = $s.IndexOf($anchorRoute); $s = $s.Substring(0, $i) + $route + $s.Substring($i)
  [IO.File]::WriteAllText($srv, $s, (New-Object System.Text.UTF8Encoding $true))
  Write-Host "server.ps1 atualizado (copia: server.ps1.bak-$stamp)" -ForegroundColor Green
}

$h = [IO.File]::ReadAllText($homeFile, [Text.Encoding]::UTF8)
if ($h -match 'href="/deposit"') { Write-Host 'home.html ja tem o cartao. Nada a fazer.' -ForegroundColor Yellow }
else {
  $m = '<div class="grid">'
  $i = $h.IndexOf($m)
  if ($i -lt 0) { Write-Host 'Nao encontrei a grelha de cartoes no home.html. O ecra funciona na mesma em /deposit.' -ForegroundColor Yellow }
  else {
    $card = @'

    <a class="card" href="/deposit">
      <div class="ico"><svg width="26" height="26" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M3 7l9-4 9 4-9 4-9-4z"/><path d="M3 12l9 4 9-4"/><path d="M3 17l9 4 9-4"/></svg></div>
      <h2>Reconcilia&ccedil;&atilde;o de dep&oacute;sito</h2>
      <p>Caixas e sacos notificados, recebidos e n&atilde;o recebidos, com a denomina&ccedil;&atilde;o declarada.</p>
      <span class="tag">S&oacute; leitura</span>
    </a>
'@
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    Copy-Item $homeFile "$homeFile.bak-$stamp"
    $j = $i + $m.Length
    $h = $h.Substring(0, $j) + $card + $h.Substring($j)
    [IO.File]::WriteAllText($homeFile, $h, (New-Object System.Text.UTF8Encoding $false))
    Write-Host 'home.html atualizado com o cartao novo.' -ForegroundColor Green
  }
}
Write-Host 'Feito. Fecha a janela do servidor, corre o start.bat e abre http://localhost:3000/deposit' -ForegroundColor Cyan

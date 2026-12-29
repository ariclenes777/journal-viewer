# Journal Viewer - versao PowerShell (sem npm, sem instalacoes)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$cfg  = Get-Content (Join-Path $root 'config.json') -Raw | ConvertFrom-Json
Add-Type -AssemblyName System.Data
$inv = [Globalization.CultureInfo]::InvariantCulture
$script:sim = @{}   # simulacoes feitas (referencia -> hora)

$cs = New-Object System.Data.SqlClient.SqlConnectionStringBuilder
$cs['Data Source']     = $cfg.server          # aceita SERVIDOR, SERVIDOR\INSTANCIA ou SERVIDOR,PORTA
$cs['Initial Catalog'] = $cfg.database
if ($cfg.integratedSecurity) { $cs['Integrated Security'] = $true }
else { $cs['User ID'] = $cfg.user; $cs['Password'] = $cfg.password }
$cs['Encrypt'] = [bool]$cfg.encrypt
$cs['TrustServerCertificate'] = [bool]$cfg.trustServerCertificate
$cs['Connect Timeout'] = 15

# ---------- JSON feito a mao (evita ConvertTo-Json) ----------
function JStr([string]$s) {
  $s = $s.Replace('\', '\\').Replace('"', '\"').Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t')
  if ($s -match '[\x00-\x1f]') {
    $s = [regex]::Replace($s, '[\x00-\x1f]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
  }
  return '"' + $s + '"'
}
function JVal($v) {
  if ($v -is [DBNull] -or $null -eq $v) { return 'null' }
  if ($v -is [bool]) { if ($v) { return 'true' } else { return 'false' } }
  if ($v -is [int] -or $v -is [long] -or $v -is [int16] -or $v -is [byte]) { return $v.ToString($inv) }
  if ($v -is [decimal]) { return $v.ToString($inv) }
  if ($v -is [double] -or $v -is [single]) {
    if ([double]::IsNaN([double]$v) -or [double]::IsInfinity([double]$v)) { return 'null' }
    return ([double]$v).ToString('R', $inv)
  }
  if ($v -is [datetime]) { return JStr ($v.ToString("yyyy-MM-dd'T'HH:mm:ss.fff'Z'", $inv)) }
  if ($v -is [byte[]]) { return JStr ('0x' + (($v | ForEach-Object { $_.ToString('X2') }) -join '')) }
  return JStr ([string]$v.ToString())
}

function Send-Bytes($ctx, [byte[]]$bytes, [string]$type, [int]$status = 200) {
  $ctx.Response.StatusCode = $status
  $ctx.Response.ContentType = $type
  $ctx.Response.ContentLength64 = $bytes.Length
  $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
  $ctx.Response.OutputStream.Close()
}
function Send-Json($ctx, [string]$json, [int]$status = 200) {
  Send-Bytes $ctx ([Text.Encoding]::UTF8.GetBytes($json)) 'application/json; charset=utf-8' $status
}
function Send-Error($ctx, [string]$msg, [int]$status = 500) {
  Send-Json $ctx ('{"error":' + (JStr $msg) + '}') $status
}


function Get-Qs($ctx, [string]$name) {
  $q = $ctx.Request.Url.Query
  if ([string]::IsNullOrEmpty($q)) { return '' }
  foreach ($pair in $q.TrimStart('?').Split('&')) {
    $kv = $pair.Split('=', 2)
    if ($kv[0] -eq $name) {
      if ($kv.Length -lt 2) { return '' }
      return [Uri]::UnescapeDataString($kv[1].Replace('+', ' '))
    }
  }
  return ''
}


function Send-File($ctx, [string]$rel) {
  Send-Bytes $ctx ([IO.File]::ReadAllBytes((Join-Path $root $rel))) 'text/html; charset=utf-8'
}

function Handle-Destructive($ctx, [string]$tool) {
  $sr = New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)
  $body = $sr.ReadToEnd() | ConvertFrom-Json
  $ref = ([string]$body.reference).Trim()
  if ($tool -eq 'unallocate') {
    $ref = $ref -replace '\s', ''
    if ($ref -notmatch '^[A-Za-z0-9_,-]{1,255}$') { Send-Error $ctx 'Referencias invalidas. Usa so letras, numeros e virgulas.' 400; return }
  }
  elseif ($tool -eq 'withdrawal') { if ($ref -notmatch '^[A-Za-z0-9_./-]{1,60}$') { Send-Error $ctx 'Referencia invalida.' 400; return } }
  elseif ($ref -notmatch '^[A-Za-z0-9_-]{1,30}$') { Send-Error $ctx 'Referencia invalida.' 400; return }
  $pfx = 'B'
  if ($tool -eq 'fixid') {
    $pfx = ([string]$body.prefix).Trim()
    if (-not $pfx) { $pfx = 'B' }
    if ($pfx -notmatch '^[A-Za-z][A-Za-z ]{0,19}$') { Send-Error $ctx 'Prefixo invalido (so letras, ate 20).' 400; return }
  }
  $simKey = "$tool|$ref|$pfx"
  $note = ([string]$body.note).Trim()
  if (-not $note) { $note = "Issue $ref" }
  if ($note.Length -gt 30) { $note = $note.Substring(0, 30) }
  $commit = ($body.mode -eq 'commit')
  if ($commit) {
    $conf = ([string]$body.confirm).Trim()
    if ($tool -eq 'unallocate') { $conf = $conf -replace '\s', '' }
    if ($conf -cne $ref) { Send-Error $ctx 'A confirmacao nao coincide com a referencia.' 400; return }
    $t = $script:sim[$simKey]
    if (-not $t -or ((Get-Date) - $t).TotalMinutes -gt 30) { Send-Error $ctx 'Faz primeiro uma simulacao desta referencia (valida 30 minutos).' 400; return }
  }
  $sqlFile = if ($tool -eq 'unallocate') { 'sql\unallocate_orders.sql' } elseif ($tool -eq 'fixid') { 'sql\fix_container_ids.sql' } elseif ($tool -eq 'withdrawal') { 'sql\delete_withdrawal.sql' } else { 'sql\delete_deposit.sql' }
  $sql = Get-Content (Join-Path $root $sqlFile) -Raw -Encoding UTF8
  $sets = New-Object System.Text.StringBuilder
  $nSets = 0
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 120
    $cmd.CommandText = $sql
    if ($tool -eq 'unallocate') {
      $a = $cmd.Parameters.Add('@ordRef', [System.Data.SqlDbType]::VarChar, 255); $a.Value = $ref
    } elseif ($tool -eq 'withdrawal') {
      $a = $cmd.Parameters.Add('@orderRef', [System.Data.SqlDbType]::VarChar, 60); $a.Value = $ref
      $b = $cmd.Parameters.Add('@note', [System.Data.SqlDbType]::VarChar, 30); $b.Value = $note
    } else {
      $a = $cmd.Parameters.Add('@depositRef', [System.Data.SqlDbType]::VarChar, 30); $a.Value = $ref
      $b = $cmd.Parameters.Add('@note', [System.Data.SqlDbType]::VarChar, 30); $b.Value = $note
      if ($tool -eq 'fixid') { $p2 = $cmd.Parameters.Add('@prefix', [System.Data.SqlDbType]::VarChar, 20); $p2.Value = $pfx }
    }
    $c = $cmd.Parameters.Add('@commit', [System.Data.SqlDbType]::Bit); $c.Value = $commit
    $r = $cmd.ExecuteReader()
    $label = ''
    do {
      if ($r.FieldCount -eq 1 -and $r.GetName(0) -eq 'StepMarker') {
        while ($r.Read()) { $label = [string]$r.GetValue(0) }
      } else {
        $n = $r.FieldCount
        $names = New-Object 'string[]' $n
        for ($i = 0; $i -lt $n; $i++) { $names[$i] = $r.GetName($i) }
        $rows = New-Object System.Text.StringBuilder
        $cnt = 0
        while ($r.Read()) {
          $cnt++
          if ($cnt -le 100) {
            if ($cnt -gt 1) { [void]$rows.Append(',') }
            [void]$rows.Append('{')
            for ($i = 0; $i -lt $n; $i++) {
              if ($i -gt 0) { [void]$rows.Append(',') }
              [void]$rows.Append((JStr $names[$i])); [void]$rows.Append(':'); [void]$rows.Append((JVal $r.GetValue($i)))
            }
            [void]$rows.Append('}')
          }
        }
        if ($nSets -gt 0) { [void]$sets.Append(',') }
        [void]$sets.Append('{"step":' + (JStr $label) + ',"count":' + $cnt + ',"columns":[' + (($names | ForEach-Object { JStr $_ }) -join ',') + '],"rows":[' + $rows.ToString() + ']}')
        $nSets++
      }
    } while ($r.NextResult())
    $r.Close()
  } finally { $conn.Close() }

  if (-not $commit) { $script:sim[$simKey] = Get-Date } else { $script:sim.Remove($simKey) }
  $logDir = Join-Path $root 'logs'
  if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
  $mode = $tool.ToUpper() + '-' + $(if ($commit) { 'COMMIT' } else { 'SIMULACAO' })
  Add-Content (Join-Path $logDir 'delete-audit.log') ("{0:yyyy-MM-dd HH:mm:ss} | {1}\{2} | {3} | {4} | nota={5}" -f (Get-Date), $env:USERDOMAIN, $env:USERNAME, $mode, $ref, $note)
  $cm = if ($commit) { 'true' } else { 'false' }
  Send-Json $ctx ('{"reference":' + (JStr $ref) + ',"committed":' + $cm + ',"sets":[' + $sets.ToString() + ']}')
}


function Handle-Tracking($ctx) {
  $start = Get-Qs $ctx 'start'; $end = Get-Qs $ctx 'end'; $src = Get-Qs $ctx 'source'
  if ($start -notmatch '^\d{4}-\d{2}-\d{2}$' -or $end -notmatch '^\d{4}-\d{2}-\d{2}$') { Send-Error $ctx 'Datas invalidas. Usa AAAA-MM-DD.' 400; return }
  $d1 = [datetime]::ParseExact($start, 'yyyy-MM-dd', $inv)
  $d2 = [datetime]::ParseExact($end, 'yyyy-MM-dd', $inv).AddDays(1)
  if ($d2 -le $d1) { Send-Error $ctx 'A data de fim tem de ser igual ou posterior a data de inicio.' 400; return }
  if ($src.Length -gt 100) { $src = $src.Substring(0, 100) }
  $max = [int]$cfg.maxRows
  $sql = Get-Content (Join-Path $root 'sql\tracking.sql') -Raw -Encoding UTF8
  $sb = New-Object System.Text.StringBuilder
  $count = 0; $truncated = $false; $colsJson = ''
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 300
    $cmd.CommandText = $sql
    [void]$cmd.Parameters.AddWithValue('@d1', $d1)
    [void]$cmd.Parameters.AddWithValue('@d2', $d2)
    [void]$cmd.Parameters.AddWithValue('@src', [string]$src)
    $r = $cmd.ExecuteReader()
    $n = $r.FieldCount
    $names = New-Object 'string[]' $n
    for ($i = 0; $i -lt $n; $i++) { $names[$i] = $r.GetName($i) }
    $colsJson = ($names | ForEach-Object { JStr $_ }) -join ','
    while ($r.Read()) {
      if ($count -ge $max) { $truncated = $true; break }
      if ($count -gt 0) { [void]$sb.Append(',') }
      [void]$sb.Append('{')
      for ($i = 0; $i -lt $n; $i++) {
        if ($i -gt 0) { [void]$sb.Append(',') }
        [void]$sb.Append((JStr $names[$i])); [void]$sb.Append(':'); [void]$sb.Append((JVal $r.GetValue($i)))
      }
      [void]$sb.Append('}')
      $count++
    }
    $r.Close()
  } finally { $conn.Close() }
  $tr = if ($truncated) { 'true' } else { 'false' }
  Send-Json $ctx ('{"start":' + (JStr $start) + ',"end":' + (JStr $end) + ',"columns":[' + $colsJson + '],"rows":[' + $sb.ToString() + '],"truncated":' + $tr + ',"max":' + $max + '}')
}


function Handle-Messages($ctx) {
  # EXEC usp_search_messages '<texto>'  (vazio = todas as mensagens, mais recentes primeiro); os restantes filtros sao feitos na pagina
  $text = Get-Qs $ctx 'text'
  if ($text.Length -gt 30) { $text = $text.Substring(0, 30) }   # o procedimento aceita no maximo 30 caracteres
  $max = 5000
  if ($cfg.messagesMax) { $max = [int]$cfg.messagesMax }
  $sb = New-Object System.Text.StringBuilder
  $count = 0; $truncated = $false; $colsJson = ''
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $chk = $conn.CreateCommand()
    $chk.CommandText = "SELECT OBJECT_ID(N'dbo.usp_search_messages', N'P')"
    $exists = $chk.ExecuteScalar()
    if ($null -eq $exists -or $exists -is [DBNull]) {
      Send-Json $ctx '{"code":"missing_procedure","error":"O procedimento usp_search_messages nao existe nesta base de dados."}' 404
      return
    }
    $cmd = $conn.CreateCommand()
    $cmd.CommandType = [System.Data.CommandType]::StoredProcedure
    $cmd.CommandText = 'dbo.usp_search_messages'
    $cmd.CommandTimeout = 600
    $pp = $cmd.Parameters.Add('@strcontent', [System.Data.SqlDbType]::NVarChar, 30); $pp.Value = $text
    $r = $cmd.ExecuteReader()
    $n = $r.FieldCount
    $names = New-Object 'string[]' $n
    for ($i = 0; $i -lt $n; $i++) { $names[$i] = $r.GetName($i) }
    $colsJson = ($names | ForEach-Object { JStr $_ }) -join ','
    while ($r.Read()) {
      if ($count -ge $max) { $truncated = $true; $cmd.Cancel(); break }
      if ($count -gt 0) { [void]$sb.Append(',') }
      [void]$sb.Append('{')
      for ($i = 0; $i -lt $n; $i++) {
        if ($i -gt 0) { [void]$sb.Append(',') }
        [void]$sb.Append((JStr $names[$i])); [void]$sb.Append(':'); [void]$sb.Append((JVal $r.GetValue($i)))
      }
      [void]$sb.Append('}')
      $count++
    }
    try { $r.Close() } catch {}
  } finally { $conn.Close() }
  $tr = if ($truncated) { 'true' } else { 'false' }
  Send-Json $ctx ('{"columns":[' + $colsJson + '],"rows":[' + $sb.ToString() + '],"truncated":' + $tr + ',"max":' + $max + '}')
}

function Clean-Sql([string]$sql) {
  # Remove comentarios e qualquer DECLARE das variaveis que a interface ja envia como parametros
  $sql = [regex]::Replace($sql, '(?s)/\*.*?\*/', '')
  $sql = [regex]::Replace($sql, '(?m)--[^\r\n]*', '')
  $sql = [regex]::Replace($sql, '(?ims)\bdeclare\s+@str(startdate|enddate|textsearch|user|area)\b.*?(?=^\s*(select|with)\b)', '')
  return $sql
}

function Handle-Journal($ctx) {
  $start = Get-Qs $ctx 'start'; $end = Get-Qs $ctx 'end'; $text = Get-Qs $ctx 'text'; $user = Get-Qs $ctx 'user'
  if ($start -notmatch '^\d{4}-\d{2}-\d{2}$' -or $end -notmatch '^\d{4}-\d{2}-\d{2}$') { Send-Error $ctx 'Datas invalidas. Usa AAAA-MM-DD.' 400; return }
  $d1 = [datetime]::ParseExact($start, 'yyyy-MM-dd', $inv)
  $d2 = [datetime]::ParseExact($end, 'yyyy-MM-dd', $inv)
  if ($d2 -lt $d1) { Send-Error $ctx 'A data de fim tem de ser igual ou posterior a data de inicio.' 400; return }
  if ($text.Length -gt 120) { $text = $text.Substring(0, 120) }
  if ($user.Length -gt 100) { $user = $user.Substring(0, 100) }
  $area = Get-Qs $ctx 'area'; if ($area -eq $null) { $area = '' }
  if ($area.Length -gt 60) { $area = $area.Substring(0, 60) }
  $max = [int]$cfg.maxRows
  $sql = Get-Content (Join-Path $root 'sql\journal.sql') -Raw -Encoding UTF8
  $sql = Clean-Sql $sql
  $sb = New-Object System.Text.StringBuilder
  $count = 0; $truncated = $false; $colsJson = ''
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 300
    $cmd.CommandText = $sql
    $p1 = $cmd.Parameters.Add('@strstartdate', [System.Data.SqlDbType]::Date); $p1.Value = $d1
    $p2 = $cmd.Parameters.Add('@strenddate', [System.Data.SqlDbType]::Date); $p2.Value = $d2
    $p3 = $cmd.Parameters.Add('@strtextsearch', [System.Data.SqlDbType]::NVarChar, 120); $p3.Value = $text
    $p4 = $cmd.Parameters.Add('@struser', [System.Data.SqlDbType]::NVarChar, 100); $p4.Value = $user
    $p5 = $cmd.Parameters.Add('@strarea', [System.Data.SqlDbType]::NVarChar, 60); $p5.Value = $area
    $r = $cmd.ExecuteReader()
    $n = $r.FieldCount
    $names = New-Object 'string[]' $n
    for ($i = 0; $i -lt $n; $i++) { $names[$i] = $r.GetName($i) }
    $colsJson = ($names | ForEach-Object { JStr $_ }) -join ','
    while ($r.Read()) {
      if ($count -ge $max) { $truncated = $true; $cmd.Cancel(); break }
      if ($count -gt 0) { [void]$sb.Append(',') }
      [void]$sb.Append('{')
      for ($i = 0; $i -lt $n; $i++) {
        if ($i -gt 0) { [void]$sb.Append(',') }
        [void]$sb.Append((JStr $names[$i])); [void]$sb.Append(':'); [void]$sb.Append((JVal $r.GetValue($i)))
      }
      [void]$sb.Append('}')
      $count++
    }
    try { $r.Close() } catch {}
  } finally { $conn.Close() }
  $tr = if ($truncated) { 'true' } else { 'false' }
  Send-Json $ctx ('{"start":' + (JStr $start) + ',"end":' + (JStr $end) + ',"columns":[' + $colsJson + '],"rows":[' + $sb.ToString() + '],"truncated":' + $tr + ',"max":' + $max + '}')
}

function Handle-InstallProc($ctx) {
  $sql = Get-Content (Join-Path $root 'sql\usp_search_messages.sql') -Raw -Encoding UTF8
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $chk = $conn.CreateCommand()
    $chk.CommandText = "SELECT OBJECT_ID(N'dbo.usp_search_messages', N'P')"
    $exists = $chk.ExecuteScalar()
    if ($null -ne $exists -and $exists -isnot [DBNull]) { Send-Error $ctx 'O procedimento ja existe. Nao foi alterado.' 409; return }
    $cmd = $conn.CreateCommand()
    $cmd.CommandText = $sql
    [void]$cmd.ExecuteNonQuery()
  } finally { $conn.Close() }
  $logDir = Join-Path $root 'logs'
  if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
  Add-Content (Join-Path $logDir 'delete-audit.log') ("{0:yyyy-MM-dd HH:mm:ss} | {1}\{2} | INSTALL-PROC | usp_search_messages" -f (Get-Date), $env:USERDOMAIN, $env:USERNAME)
  Send-Json $ctx '{"ok":true}'
}

# Le todos os result sets de um reader. Um set com uma so coluna 'StepMarker' da o nome ao passo seguinte.
# Devolve o JSON dos sets (sem os [ ]), ate 100 linhas por set.
function Read-StepSets($r) {
  $sets = New-Object System.Text.StringBuilder
  $nSets = 0
  $label = ''
  do {
    if ($r.FieldCount -eq 1 -and $r.GetName(0) -eq 'StepMarker') {
      while ($r.Read()) { $label = [string]$r.GetValue(0) }
    } elseif ($r.FieldCount -gt 0) {
      $n = $r.FieldCount
      $names = New-Object 'string[]' $n
      for ($i = 0; $i -lt $n; $i++) { $names[$i] = $r.GetName($i) }
      $rows = New-Object System.Text.StringBuilder
      $cnt = 0
      while ($r.Read()) {
        $cnt++
        if ($cnt -le 100) {
          if ($cnt -gt 1) { [void]$rows.Append(',') }
          [void]$rows.Append('{')
          for ($i = 0; $i -lt $n; $i++) {
            if ($i -gt 0) { [void]$rows.Append(',') }
            [void]$rows.Append((JStr $names[$i])); [void]$rows.Append(':'); [void]$rows.Append((JVal $r.GetValue($i)))
          }
          [void]$rows.Append('}')
        }
      }
      if ($nSets -gt 0) { [void]$sets.Append(',') }
      [void]$sets.Append('{"step":' + (JStr $label) + ',"count":' + $cnt + ',"columns":[' + (($names | ForEach-Object { JStr $_ }) -join ',') + '],"rows":[' + $rows.ToString() + ']}')
      $nSets++
    }
  } while ($r.NextResult())
  return $sets.ToString()
}

# Configuracoes depois do restore diario na VM. Dados em postrestore.json (fora do Git):
#   { "host": "WIN-4AO6NDOC465", "boUser": "Administrator", "boPassword": "..." }
function Handle-PostRestore($ctx) {
  $sr = New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)
  $raw = $sr.ReadToEnd()
  $body = if ($raw) { $raw | ConvertFrom-Json } else { $null }
  $commit = ($null -ne $body -and $body.mode -eq 'commit')

  $prFile = Join-Path $root 'postrestore.json'
  if (-not (Test-Path $prFile)) { Send-Error $ctx 'Falta o ficheiro postrestore.json na pasta da aplicacao (copia postrestore.example.json e preenche a password do BO).' 400; return }
  $pr = Get-Content $prFile -Raw -Encoding UTF8 | ConvertFrom-Json
  $prHost = ([string]$pr.host).Trim()
  if (-not $prHost) { $prHost = ([string]$cfg.server).Split('\')[0].Split(',')[0].Trim() }
  $boUser = ([string]$pr.boUser).Trim()
  if (-not $boUser) { $boUser = 'Administrator' }
  $boPassword = [string]$pr.boPassword
  if ($prHost -notmatch '^[A-Za-z0-9._-]{1,100}$') { Send-Error $ctx 'O "host" em postrestore.json e invalido.' 400; return }
  if (-not $boPassword) { Send-Error $ctx 'Falta a "boPassword" em postrestore.json.' 400; return }

  $simKey = 'postrestore|' + $prHost
  if ($commit) {
    $t = $script:sim[$simKey]
    if (-not $t -or ((Get-Date) - $t).TotalMinutes -gt 30) { Send-Error $ctx 'Faz primeiro uma simulacao (valida 30 minutos).' 400; return }
  }

  $sql = Get-Content (Join-Path $root 'sql\post_restore.sql') -Raw -Encoding UTF8
  $procState = ''
  $setsJson = ''
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $chk = $conn.CreateCommand()
    $chk.CommandText = "SELECT OBJECT_ID(N'dbo.usp_search_messages', N'P')"
    $o = $chk.ExecuteScalar()
    $procExists = ($null -ne $o -and $o -isnot [DBNull])

    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 120
    $cmd.CommandText = $sql
    $p = $cmd.Parameters.Add('@host', [System.Data.SqlDbType]::NVarChar, 100); $p.Value = $prHost
    $p = $cmd.Parameters.Add('@boUser', [System.Data.SqlDbType]::NVarChar, 100); $p.Value = $boUser
    $p = $cmd.Parameters.Add('@boPassword', [System.Data.SqlDbType]::NVarChar, 200); $p.Value = $boPassword
    $p = $cmd.Parameters.Add('@commit', [System.Data.SqlDbType]::Bit); $p.Value = $commit
    try {
      $r = $cmd.ExecuteReader()
      try { $setsJson = Read-StepSets $r } finally { $r.Close() }
    } catch {
      $m = $_.Exception.Message
      if ($_.Exception.InnerException) { $m = $_.Exception.InnerException.Message }
      Send-Error $ctx $m 400; return
    }

    # So chega aqui se o servidor for a VM configurada (o SQL bloqueia antes de alterar).
    if ($procExists) { $procState = 'Ja existe. Nao foi alterado.' }
    elseif ($commit) {
      $ps = Get-Content (Join-Path $root 'sql\usp_search_messages.sql') -Raw -Encoding UTF8
      $ic = $conn.CreateCommand()
      $ic.CommandText = $ps
      [void]$ic.ExecuteNonQuery()
      $procState = 'Instalado agora.'
    }
    else { $procState = 'Nao existe. Sera instalado ao aplicar.' }
  } finally { $conn.Close() }

  if (-not $commit) { $script:sim[$simKey] = Get-Date } else { $script:sim.Remove($simKey) }
  $logDir = Join-Path $root 'logs'
  if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
  $mode = 'POSTRESTORE-' + $(if ($commit) { 'COMMIT' } else { 'SIMULACAO' })
  Add-Content (Join-Path $logDir 'delete-audit.log') ("{0:yyyy-MM-dd HH:mm:ss} | {1}\{2} | {3} | {4}" -f (Get-Date), $env:USERDOMAIN, $env:USERNAME, $mode, $prHost)

  $procSet = '{"step":"0. PROCEDIMENTO usp_search_messages","count":1,"columns":["ESTADO"],"rows":[{"ESTADO":' + (JStr $procState) + '}]}'
  $all = $procSet + $(if ($setsJson) { ',' + $setsJson } else { '' })
  $cm = if ($commit) { 'true' } else { 'false' }
  Send-Json $ctx ('{"host":' + (JStr $prHost) + ',"committed":' + $cm + ',"sets":[' + $all + ']}')
}

function Run-DashSql([string]$file, $d1, $d2) {
  # corre um ficheiro sql do dashboard e devolve {"sets":[...]} ou {"error":"..."} - uma falha nao derruba as outras seccoes
  try {
    $sql = Get-Content (Join-Path $root ('sql\' + $file)) -Raw -Encoding UTF8
    $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
    try {
      $conn.Open()
      $cmd = $conn.CreateCommand()
      $cmd.CommandTimeout = 300
      $cmd.CommandText = $sql
      $p1 = $cmd.Parameters.Add('@d1', [System.Data.SqlDbType]::DateTime2); $p1.Value = $d1
      $p2 = $cmd.Parameters.Add('@d2', [System.Data.SqlDbType]::DateTime2); $p2.Value = $d2
      $r = $cmd.ExecuteReader()
      $sets = New-Object System.Collections.Generic.List[string]
      do { $sets.Add((Read-Set $r 5000)) } while ($r.NextResult())
      $r.Close()
      return '{"sets":[' + ($sets -join ',') + ']}'
    } finally { $conn.Close() }
  } catch {
    $m = $_.Exception.Message
    if ($_.Exception.InnerException) { $m = $_.Exception.InnerException.Message }
    return '{"error":' + (JStr $m) + '}'
  }
}
function Get-StaleFile([string]$kind) { if ($kind -eq 'withdrawal') { 'sql\stale_withdrawals.sql' } else { 'sql\stale_deposits.sql' } }
function Get-StaleRefs([string]$kind, [int]$days) {
  # referencias dos depositos pendentes (sem rececao) ha mais de $days dias - mesma regra da lista
  $set = New-Object 'System.Collections.Generic.HashSet[string]'
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 120
    $cmd.CommandText = Get-Content (Join-Path $root (Get-StaleFile $kind)) -Raw -Encoding UTF8
    $p1 = $cmd.Parameters.Add('@days', [System.Data.SqlDbType]::Int); $p1.Value = $days
    $r = $cmd.ExecuteReader()
    while ($r.Read()) { [void]$set.Add([string]$r.GetValue(0)) }
    $r.Close()
  } finally { $conn.Close() }
  return ,$set
}

function Invoke-RequestDelete([string]$kind, [string]$ref, [string]$note, [bool]$commit) {
  # corre o script de apagar (deposito ou levantamento) para um pedido, numa transacao propria, e devolve so os totais
  $res = @{ ref = $ref; ok = $true; error = ''; del = 0; upd = 0 }
  try {
    $file = if ($kind -eq 'withdrawal') { 'sql\delete_withdrawal.sql' } else { 'sql\delete_deposit.sql' }
    $sql = Get-Content (Join-Path $root $file) -Raw -Encoding UTF8
    $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
    try {
      $conn.Open()
      $cmd = $conn.CreateCommand()
      $cmd.CommandTimeout = 300
      $cmd.CommandText = $sql
      if ($kind -eq 'withdrawal') { $a = $cmd.Parameters.Add('@orderRef', [System.Data.SqlDbType]::VarChar, 60) }
      else { $a = $cmd.Parameters.Add('@depositRef', [System.Data.SqlDbType]::VarChar, 30) }
      $a.Value = $ref
      $b = $cmd.Parameters.Add('@note', [System.Data.SqlDbType]::VarChar, 30); $b.Value = $note
      $c = $cmd.Parameters.Add('@commit', [System.Data.SqlDbType]::Bit); $c.Value = $commit
      $r = $cmd.ExecuteReader()
      $label = ''
      do {
        if ($r.FieldCount -eq 1 -and $r.GetName(0) -eq 'StepMarker') {
          while ($r.Read()) { $label = [string]$r.GetValue(0) }
        } else {
          $cnt = 0
          while ($r.Read()) { $cnt++ }
          if ($label -match 'DELETE') { $res.del += $cnt }
          elseif ($kind -eq 'withdrawal' -and $label -match 'INVALIDATE|RELEASE|UPDATE') { $res.upd += $cnt }
          elseif ($kind -ne 'withdrawal' -and $label -match '^(7|8|9|10|11|14|15|16|17|22)\.') { $res.upd += $cnt }
        }
      } while ($r.NextResult())
      $r.Close()
    } finally { $conn.Close() }
  } catch {
    $m = $_.Exception.Message
    if ($_.Exception.InnerException) { $m = $_.Exception.InnerException.Message }
    $res.ok = $false; $res.error = $m
  }
  return $res
}

function Handle-DeleteBatch($ctx) {
  # apagar pedidos pendentes em massa (depositos ou levantamentos): simular todos -> confirmar "APAGAR n" -> gravar
  # So aceita referencias que AINDA estao na lista de pendentes ha mais de N dias, e (ao gravar) simuladas ha menos de 30 min.
  $sr = New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)
  $body = $sr.ReadToEnd() | ConvertFrom-Json
  $refs = @($body.refs | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ } | Select-Object -Unique)
  if ($refs.Count -lt 1) { Send-Error $ctx 'Nenhum pedido selecionado.' 400; return }
  if ($refs.Count -gt 200) { Send-Error $ctx 'Maximo 200 pedidos de cada vez.' 400; return }
  $kind = if ([string]$body.kind -eq 'withdrawal') { 'withdrawal' } else { 'deposit' }
  $rx = if ($kind -eq 'withdrawal') { '^[A-Za-z0-9_./-]{1,60}$' } else { '^[A-Za-z0-9_-]{1,30}$' }
  foreach ($x in $refs) { if ($x -notmatch $rx) { Send-Error $ctx ('Referencia invalida: ' + $x) 400; return } }
  $days = 30
  if ([string]$body.days -match '^\d{1,4}$') { $days = [int]$body.days }
  if ($days -lt 1) { $days = 1 }
  $commit = ($body.mode -eq 'commit')
  if ($commit) {
    $expect = 'APAGAR ' + $refs.Count
    if (([string]$body.confirm).Trim() -cne $expect) { Send-Error $ctx ('Escreve exatamente: ' + $expect) 400; return }
    $missing = @($refs | Where-Object { $t = $script:sim["$kind|$_|B"]; -not $t -or ((Get-Date) - $t).TotalMinutes -gt 30 })
    if ($missing.Count) { Send-Error $ctx ('Simula primeiro (valido 30 minutos): ' + ($missing -join ', ')) 400; return }
  }
  $stale = Get-StaleRefs $kind $days
  $logDir = Join-Path $root 'logs'
  if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
  $mode = $kind.ToUpper() + '-LOTE-' + $(if ($commit) { 'COMMIT' } else { 'SIMULACAO' })
  $out = New-Object System.Collections.Generic.List[string]
  foreach ($x in $refs) {
    $note = ('Pendente ' + $x); if ($note.Length -gt 30) { $note = $note.Substring(0, 30) }
    if (-not $stale.Contains($x)) {
      $res = @{ ref = $x; ok = $false; error = ('Ja nao esta na lista de pendentes ha mais de ' + $days + ' dias.'); del = 0; upd = 0 }
    } else {
      $res = Invoke-RequestDelete $kind $x $note $commit
      if ($res.ok) { if ($commit) { $script:sim.Remove("$kind|$x|B") } else { $script:sim["$kind|$x|B"] = Get-Date } }
    }
    $st = if ($res.ok) { 'ok' } else { 'erro=' + $res.error }
    Add-Content (Join-Path $logDir 'delete-audit.log') ("{0:yyyy-MM-dd HH:mm:ss} | {1}\{2} | {3} | {4} | nota={5} | {6}" -f (Get-Date), $env:USERDOMAIN, $env:USERNAME, $mode, $x, $note, $st)
    $ok = if ($res.ok) { 'true' } else { 'false' }
    $out.Add('{"ref":' + (JStr $x) + ',"ok":' + $ok + ',"error":' + (JStr $res.error) + ',"del":' + $res.del + ',"upd":' + $res.upd + '}')
  }
  $cm = if ($commit) { 'true' } else { 'false' }
  Send-Json $ctx ('{"committed":' + $cm + ',"kind":' + (JStr $kind) + ',"days":' + $days + ',"results":[' + ($out -join ',') + ']}')
}

function Handle-StaleDeposits($ctx) {
  # so leitura: depositos pendentes (sem rececao) ha mais de N dias, para escolher na pagina Apagar deposito
  $days = 30
  $q = Get-Qs $ctx 'days'
  if ($q -match '^\d{1,4}$') { $days = [int]$q }
  if ($days -lt 1) { $days = 1 }
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 120
    $kind = if ((Get-Qs $ctx 'kind') -eq 'withdrawal') { 'withdrawal' } else { 'deposit' }
    $cmd.CommandText = Get-Content (Join-Path $root (Get-StaleFile $kind)) -Raw -Encoding UTF8
    $p1 = $cmd.Parameters.Add('@days', [System.Data.SqlDbType]::Int); $p1.Value = $days
    $r = $cmd.ExecuteReader()
    $sets = New-Object System.Collections.Generic.List[string]
    do { $sets.Add((Read-Set $r 500)) } while ($r.NextResult())
    $r.Close()
  } finally { $conn.Close() }
  Send-Json $ctx ('{"days":' + $days + ',"sets":[' + ($sets -join ',') + ']}')
}
function Handle-DashSummary($ctx) {
  $start = Get-Qs $ctx 'start'; $end = Get-Qs $ctx 'end'
  if ($start -notmatch '^\d{4}-\d{2}-\d{2}$' -or $end -notmatch '^\d{4}-\d{2}-\d{2}$') { Send-Error $ctx 'Datas invalidas. Usa AAAA-MM-DD.' 400; return }
  $d1 = [datetime]::ParseExact($start, 'yyyy-MM-dd', $inv)
  $d2 = [datetime]::ParseExact($end, 'yyyy-MM-dd', $inv).AddDays(1)
  if ($d2 -le $d1) { Send-Error $ctx 'A data de fim tem de ser igual ou posterior a data de inicio.' 400; return }
  if (($d2 - $d1).TotalDays -gt 3700) { Send-Error $ctx 'Periodo demasiado longo (maximo 10 anos).' 400; return }
  $dep = Run-DashSql 'dash_deposits.sql' $d1 $d2
  $wd  = Run-DashSql 'dash_withdrawals.sql' $d1 $d2
  # parts=dw: so depositos e levantamentos (usado para o periodo anterior, sem repetir SAP e selos)
  if ((Get-Qs $ctx 'parts') -eq 'dw') { $sap = 'null'; $sl = 'null'; $ops = 'null' }
  else {
    $sap = Run-DashSql 'dash_sap.sql' $d1 $d2
    $sl  = Run-DashSql 'dash_seals.sql' $d1 $d2
    $ops = Run-DashSql 'dash_ops.sql' $d1 $d2
  }
  Send-Json $ctx ('{"start":' + (JStr $start) + ',"end":' + (JStr $end) + ',"deposits":' + $dep + ',"withdrawals":' + $wd + ',"sap":' + $sap + ',"seals":' + $sl + ',"ops":' + $ops + '}')
}
function Handle-DashRange($ctx) {
  $t = Run-DashSql 'dash_range.sql' ([datetime]::Today) ([datetime]::Today)
  Send-Json $ctx $t
}
function Handle-Dashboard($ctx) {
  $start = Get-Qs $ctx 'start'; $end = Get-Qs $ctx 'end'
  if ($start -notmatch '^\d{4}-\d{2}-\d{2}$' -or $end -notmatch '^\d{4}-\d{2}-\d{2}$') { Send-Error $ctx 'Datas invalidas. Usa AAAA-MM-DD.' 400; return }
  $d1 = [datetime]::ParseExact($start, 'yyyy-MM-dd', $inv)
  $d2 = [datetime]::ParseExact($end, 'yyyy-MM-dd', $inv).AddDays(1)
  if ($d2 -le $d1) { Send-Error $ctx 'A data de fim tem de ser igual ou posterior a data de inicio.' 400; return }
  if (($d2 - $d1).TotalDays -gt 366) { Send-Error $ctx 'Periodo demasiado longo (maximo 366 dias).' 400; return }
  $sql = Get-Content (Join-Path $root 'sql\dashboard_movements.sql') -Raw -Encoding UTF8
  $sb = New-Object System.Text.StringBuilder
  $count = 0; $colsJson = ''
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 600
    $cmd.CommandText = $sql
    $p1 = $cmd.Parameters.Add('@d1', [System.Data.SqlDbType]::DateTime2); $p1.Value = $d1
    $p2 = $cmd.Parameters.Add('@d2', [System.Data.SqlDbType]::DateTime2); $p2.Value = $d2
    $r = $cmd.ExecuteReader()
    $n = $r.FieldCount
    $names = New-Object 'string[]' $n
    for ($i = 0; $i -lt $n; $i++) { $names[$i] = $r.GetName($i) }
    $colsJson = ($names | ForEach-Object { JStr $_ }) -join ','
    while ($r.Read()) {
      if ($count -gt 0) { [void]$sb.Append(',') }
      [void]$sb.Append('{')
      for ($i = 0; $i -lt $n; $i++) {
        if ($i -gt 0) { [void]$sb.Append(',') }
        [void]$sb.Append((JStr $names[$i])); [void]$sb.Append(':'); [void]$sb.Append((JVal $r.GetValue($i)))
      }
      [void]$sb.Append('}')
      $count++
    }
    $r.Close()
  } finally { $conn.Close() }
  Send-Json $ctx ('{"start":' + (JStr $start) + ',"end":' + (JStr $end) + ',"columns":[' + $colsJson + '],"rows":[' + $sb.ToString() + ']}')
}

function Handle-Seals($ctx) {
  $raw = Get-Qs $ctx 'codes'
  $codes = @($raw -split '[\s,;]+' | Where-Object { $_ -ne '' } | Select-Object -Unique)
  if ($codes.Count -eq 0) { Send-Error $ctx 'Indica pelo menos uma CBS ou um selo.' 400; return }
  if ($codes.Count -gt 200) { Send-Error $ctx 'Maximo de 200 codigos por consulta.' 400; return }
  foreach ($c in $codes) {
    if ($c -notmatch '^[A-Za-z0-9_.-]{1,60}$') { Send-Error $ctx ('Codigo invalido: ' + $c) 400; return }
  }
  $sql = Get-Content (Join-Path $root 'sql\cbs_seals.sql') -Raw -Encoding UTF8
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 60
    $cmd.CommandText = $sql
    $pp = $cmd.Parameters.Add('@codes', [System.Data.SqlDbType]::VarChar, 4000); $pp.Value = ($codes -join ',')
    $r = $cmd.ExecuteReader()
    $set1 = Read-Set $r 5000
    $r.Close()
  } finally { $conn.Close() }
  Send-Json $ctx ('{"codes":[' + (($codes | ForEach-Object { JStr $_ }) -join ',') + '],"seals":' + $set1 + '}')
}

# ---------- Trocar de sala (Compass VMS.dll.config) ----------
# Comenta / descomenta as linhas <add key="Room" value="..."/> de <appSettings>, como se faz a mao.
# Antes de gravar: copia o ficheiro para backups\, confirma que o XML continua valido e que fica uma so sala ativa.
$script:roomRx = '^(?<ind>\s*)(?<open><!--\s*)?<add\s+key\s*=\s*"Room"\s+value\s*=\s*"(?<val>[^"]*)"\s*/>(?<close>\s*-->)?\s*$'

function Get-CompassConfigPath {
  $pth = [string]$cfg.compassConfig
  if (-not $pth) { $pth = 'C:\Program Files (x86)\Giesecke Devrient\Compass VMS\Compass VMS.dll.config' }
  return $pth
}

function Read-TextKeep([string]$path) {
  # le o ficheiro guardando a codificacao (UTF-8 com/sem BOM, ou ANSI) e o fim de linha, para gravar igual
  $bytes = [IO.File]::ReadAllBytes($path)
  $bom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
  $start = if ($bom) { 3 } else { 0 }
  $utf8 = New-Object System.Text.UTF8Encoding($false, $true)
  try { $text = $utf8.GetString($bytes, $start, $bytes.Length - $start); $enc = 'utf8' }
  catch { $text = [Text.Encoding]::GetEncoding(1252).GetString($bytes); $enc = 'ansi' }
  $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
  return @{ text = $text; bom = $bom; enc = $enc; nl = $nl }
}

function Get-RoomInfo([string]$path) {
  $f = Read-TextKeep $path
  $rooms = New-Object System.Collections.Generic.List[object]
  foreach ($line in ($f.text -split "`r?`n")) {
    $m = [regex]::Match($line, $script:roomRx)
    if ($m.Success) {
      $commented = $m.Groups['open'].Success -and $m.Groups['close'].Success
      $rooms.Add(@{ value = $m.Groups['val'].Value; active = (-not $commented) })
    }
  }
  return @{ file = $f; rooms = $rooms }
}

function Set-RoomText([hashtable]$f, [string]$room) {
  # devolve o texto novo com so $room ativa; erro se a sala nao existir ou o resultado nao for valido
  $lines = $f.text -split "`r?`n"
  $found = 0; $active = 0
  for ($i = 0; $i -lt $lines.Length; $i++) {
    $m = [regex]::Match($lines[$i], $script:roomRx)
    if (-not $m.Success) { continue }
    $v = $m.Groups['val'].Value; $ind = $m.Groups['ind'].Value
    $add = '<add key="Room" value="' + $v + '"/>'
    if ($v -ceq $room) { $lines[$i] = $ind + $add; $found++; $active++ }
    else { $lines[$i] = $ind + '<!-- ' + $add + ' -->' }
  }
  if ($found -ne 1) { throw ('A sala "' + $room + '" nao existe no ficheiro (ou aparece ' + $found + ' vezes).') }
  $new = $lines -join $f.nl
  try { [void]([xml]$new) } catch { throw ('O ficheiro ficaria com XML invalido; nada foi gravado. ' + $_.Exception.Message) }
  $chk = Get-RoomsFromText $new
  if (@($chk | Where-Object { $_.active }).Count -ne 1) { throw 'Depois da troca nao ficaria exatamente uma sala ativa; nada foi gravado.' }
  return $new
}

function Get-RoomsFromText([string]$text) {
  foreach ($line in ($text -split "`r?`n")) {
    $m = [regex]::Match($line, $script:roomRx)
    if ($m.Success) { @{ value = $m.Groups['val'].Value; active = -not ($m.Groups['open'].Success -and $m.Groups['close'].Success) } }
  }
}

function Write-TextKeep([string]$path, [hashtable]$f, [string]$text) {
  if ($f.enc -eq 'ansi') { $bytes = [Text.Encoding]::GetEncoding(1252).GetBytes($text) }
  else {
    $body = (New-Object System.Text.UTF8Encoding($false)).GetBytes($text)
    if ($f.bom) { [byte[]]$bytes = [byte[]](0xEF, 0xBB, 0xBF) + $body } else { $bytes = $body }
  }
  [IO.File]::WriteAllBytes($path, $bytes)
}

function Test-IsAdmin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Handle-Room($ctx) {
  $path = Get-CompassConfigPath
  if (-not (Test-Path -LiteralPath $path)) { Send-Error $ctx ('Nao encontrei o ficheiro: ' + $path + ' (podes indicar outro caminho em config.json, "compassConfig").') 404; return }
  if ($ctx.Request.HttpMethod -eq 'POST') {
    $sr = New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)
    $body = $sr.ReadToEnd() | ConvertFrom-Json
    $room = [string]$body.room
    if (-not $room -or $room.Length -gt 100) { Send-Error $ctx 'Escolhe uma sala.' 400; return }
    $info = Get-RoomInfo $path
    $before = @($info.rooms | Where-Object { $_.active } | ForEach-Object { $_.value }) -join ', '
    try { $new = Set-RoomText $info.file $room } catch { Send-Error $ctx $_.Exception.Message 400; return }
    $bdir = Join-Path $root 'backups'
    if (-not (Test-Path $bdir)) { New-Item -ItemType Directory -Path $bdir | Out-Null }
    $bak = Join-Path $bdir ('Compass VMS.dll.config.' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Copy-Item -LiteralPath $path -Destination $bak
    try { Write-TextKeep $path $info.file $new }
    catch [UnauthorizedAccessException] { Send-Error $ctx 'Sem permissao para gravar em Program Files. Fecha e abre o start.bat e aceita a pergunta de administrador.' 403; return }
    catch { Send-Error $ctx ('Nao foi possivel gravar: ' + $_.Exception.Message) 500; return }
    $logDir = Join-Path $root 'logs'
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
    Add-Content (Join-Path $logDir 'delete-audit.log') ("{0:yyyy-MM-dd HH:mm:ss} | {1}\{2} | TROCAR-SALA | {3} -> {4} | backup={5}" -f (Get-Date), $env:USERDOMAIN, $env:USERNAME, $before, $room, $bak)
  }
  $info = Get-RoomInfo $path
  $list = ($info.rooms | ForEach-Object { '{"value":' + (JStr $_.value) + ',"active":' + $(if ($_.active) { 'true' } else { 'false' }) + '}' }) -join ','
  $adm = if (Test-IsAdmin) { 'true' } else { 'false' }
  $saved = if ($ctx.Request.HttpMethod -eq 'POST') { 'true' } else { 'false' }
  Send-Json $ctx ('{"path":' + (JStr $path) + ',"admin":' + $adm + ',"saved":' + $saved + ',"rooms":[' + $list + ']}')
}

# ---------- Autenticacao da area "Alterar dados" ----------
# Password guardada so como hash PBKDF2 (auth.json, com sal). Sessao em memoria, cookie HttpOnly, expira ao fim de 30 min sem uso.
$script:sessions = @{}
$script:authFails = 0
$script:authLockUntil = [datetime]::MinValue
$script:protPages = @('/room', '/delete', '/unallocate', '/fixid', '/postrestore')
$script:protApis  = @('/api/room', '/api/delete', '/api/delete/withdrawal', '/api/delete/stale', '/api/delete/batch', '/api/unallocate', '/api/fixid', '/api/messages/install', '/api/postrestore')

function Write-AuthLog([string]$what) {
  $logDir = Join-Path $root 'logs'
  if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }
  Add-Content (Join-Path $logDir 'delete-audit.log') ("{0:yyyy-MM-dd HH:mm:ss} | {1}\{2} | {3}" -f (Get-Date), $env:USERDOMAIN, $env:USERNAME, $what)
}
function Test-Password([string]$pw) {
  $f = Join-Path $root 'auth.json'
  if (-not (Test-Path $f)) { return $false }          # sem auth.json fica tudo bloqueado
  $a = Get-Content $f -Raw | ConvertFrom-Json
  $salt = [Convert]::FromBase64String([string]$a.salt)
  $kdf = New-Object System.Security.Cryptography.Rfc2898DeriveBytes($pw, $salt, [int]$a.iterations)
  try { $h = $kdf.GetBytes(32) } finally { $kdf.Dispose() }
  $exp = [Convert]::FromBase64String([string]$a.hash)
  if ($h.Length -ne $exp.Length) { return $false }
  $d = 0
  for ($i = 0; $i -lt $h.Length; $i++) { $d = $d -bor ($h[$i] -bxor $exp[$i]) }   # comparacao em tempo constante
  return ($d -eq 0)
}
function Test-Session($ctx) {
  $c = $ctx.Request.Cookies['cs']
  if (-not $c) { return $false }
  $t = [string]$c.Value
  if ($t -notmatch '^[0-9a-f]{64}$') { return $false }
  if ($script:sessions.ContainsKey($t)) {
    if ($script:sessions[$t] -gt (Get-Date)) { $script:sessions[$t] = (Get-Date).AddMinutes(30); return $true }
    $script:sessions.Remove($t)
  }
  return $false
}
function Handle-Login($ctx) {
  $sr = New-Object IO.StreamReader($ctx.Request.InputStream, [Text.Encoding]::UTF8)
  $body = $sr.ReadToEnd() | ConvertFrom-Json
  $pw = [string]$body.password
  if ((Get-Date) -lt $script:authLockUntil) {
    $s = [int]([math]::Ceiling(($script:authLockUntil - (Get-Date)).TotalSeconds))
    Send-Error $ctx ('Demasiadas tentativas. Aguarda ' + $s + ' segundos.') 429; return
  }
  if ($pw.Length -gt 200) { $ok = $false } else { $ok = Test-Password $pw }
  if ($ok) {
    $script:authFails = 0
    $bytes = New-Object 'byte[]' 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $rng.GetBytes($bytes); $rng.Dispose()
    $tok = (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
    $script:sessions[$tok] = (Get-Date).AddMinutes(30)
    $ctx.Response.AppendHeader('Set-Cookie', 'cs=' + $tok + '; Path=/; HttpOnly; SameSite=Strict')
    Write-AuthLog 'LOGIN OK (area Alterar dados)'
    Send-Json $ctx '{"ok":true}'
  } else {
    $script:authFails++
    Write-AuthLog 'LOGIN FALHOU'
    if ($script:authFails -ge 5) { $script:authFails = 0; $script:authLockUntil = (Get-Date).AddSeconds(60) }
    Start-Sleep -Milliseconds 600
    Send-Error $ctx 'Password incorreta.' 401
  }
}
function Handle-Logout($ctx) {
  $c = $ctx.Request.Cookies['cs']
  if ($c -and $script:sessions.ContainsKey([string]$c.Value)) { $script:sessions.Remove([string]$c.Value) }
  $ctx.Response.AppendHeader('Set-Cookie', 'cs=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0')
  Write-AuthLog 'LOGOUT'
  Send-Json $ctx '{"ok":true}'
}

function Read-Set($r, [int]$max) {
  $n = $r.FieldCount
  $names = New-Object 'string[]' $n
  for ($i = 0; $i -lt $n; $i++) { $names[$i] = $r.GetName($i) }
  $sb = New-Object System.Text.StringBuilder
  $count = 0
  while ($r.Read()) {
    if ($count -ge $max) { break }
    if ($count -gt 0) { [void]$sb.Append(',') }
    [void]$sb.Append('{')
    for ($i = 0; $i -lt $n; $i++) {
      if ($i -gt 0) { [void]$sb.Append(',') }
      [void]$sb.Append((JStr $names[$i])); [void]$sb.Append(':'); [void]$sb.Append((JVal $r.GetValue($i)))
    }
    [void]$sb.Append('}')
    $count++
  }
  return ('{"columns":[' + (($names | ForEach-Object { JStr $_ }) -join ',') + '],"rows":[' + $sb.ToString() + ']}')
}

function Handle-Barcode($ctx) {
  $raw = Get-Qs $ctx 'codes'
  $codes = @($raw -split '[,;\r\n]+' | ForEach-Object { ($_ -replace '\s+', ' ').Trim() } | Where-Object { $_ -ne '' } | Select-Object -Unique)   # separa por virgula/linha: os IDs podem ter espaco (B 251)
  if ($codes.Count -eq 0) { Send-Error $ctx 'Indica pelo menos um barcode.' 400; return }
  if ($codes.Count -gt 100) { Send-Error $ctx 'Maximo de 100 barcodes por consulta.' 400; return }
  foreach ($c in $codes) {
    if ($c -notmatch '^[A-Za-z0-9_. -]{1,60}$') { Send-Error $ctx ('Barcode invalido: ' + $c) 400; return }
  }
  $sql = Get-Content (Join-Path $root 'sql\barcode.sql') -Raw -Encoding UTF8
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 60
    $cmd.CommandText = $sql
    $pp = $cmd.Parameters.Add('@barcodes', [System.Data.SqlDbType]::VarChar, 4000); $pp.Value = ($codes -join ',')
    $r = $cmd.ExecuteReader()
    $set1 = Read-Set $r 2000
    [void]$r.NextResult()
    $set2 = Read-Set $r 2000
    [void]$r.NextResult()
    $set3 = Read-Set $r 2000
    [void]$r.NextResult()
    $set4 = Read-Set $r 2000
    $r.Close()
  } finally { $conn.Close() }
  Send-Json $ctx ('{"codes":[' + (($codes | ForEach-Object { JStr $_ }) -join ',') + '],"containers":' + $set1 + ',"units":' + $set2 + ',"receiving":' + $set3 + ',"txncat":' + $set4 + '}')
}

function Handle-BarcodeList($ctx) {
  $sql = Get-Content (Join-Path $root 'sql\barcode_list.sql') -Raw -Encoding UTF8
  $conn = New-Object System.Data.SqlClient.SqlConnection $cs.ConnectionString
  try {
    $conn.Open()
    $cmd = $conn.CreateCommand()
    $cmd.CommandTimeout = 180
    $cmd.CommandText = $sql
    $r = $cmd.ExecuteReader()
    $set = Read-Set $r 100000
    $r.Close()
  } finally { $conn.Close() }
  Send-Json $ctx $set
}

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
    [void]$r.NextResult(); $s6 = Read-Set $r 40000
    $r.Close()
  } finally { $conn.Close() }
  Send-Json $ctx ('{"ref":' + (JStr $ref) + ',"deposit":' + $s1 + ',"containers":' + $s2 + ',"units":' + $s3 + ',"receiving":' + $s4 + ',"txncat":' + $s5 + ',"cbsseals":' + $s6 + '}')
}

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
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$($cfg.port)/")
$listener.Start()
Write-Host "Journal Viewer em http://localhost:$($cfg.port)  (Ctrl+C para parar)"

while ($listener.IsListening) {
  $ctx = $listener.GetContext()
  try {
    $path = $ctx.Request.Url.AbsolutePath
    if ($script:protPages -contains $path -and -not (Test-Session $ctx)) {
      $ctx.Response.StatusCode = 302; $ctx.Response.RedirectLocation = '/?unlock=' + $path; $ctx.Response.Close()
    }
    elseif ($script:protApis -contains $path -and -not (Test-Session $ctx)) { Send-Error $ctx 'Area protegida: volta ao inicio e introduz a password.' 401 }
    elseif ($path -eq '/api/login' -and $ctx.Request.HttpMethod -eq 'POST') { Handle-Login $ctx }
    elseif ($path -eq '/api/logout' -and $ctx.Request.HttpMethod -eq 'POST') { Handle-Logout $ctx }
    elseif ($path -eq '/api/auth/status') { Send-Json $ctx ('{"unlocked":' + $(if (Test-Session $ctx) { 'true' } else { 'false' }) + '}') }
    elseif ($path -eq '/') { Send-File $ctx 'public\home.html' }
    elseif ($path -eq '/journal') { Send-File $ctx 'public\index.html' }
    elseif ($path -eq '/delete') { Send-File $ctx 'public\delete.html' }
    elseif ($path -eq '/room') { Send-File $ctx 'public\room.html' }
    elseif ($path -eq '/leitor') { Send-File $ctx 'public\leitor.html' }
    elseif ($path -eq '/api/room') { Handle-Room $ctx }
    elseif ($path -eq '/api/delete' -and $ctx.Request.HttpMethod -eq 'POST') { Handle-Destructive $ctx 'deposit' }
    elseif ($path -eq '/api/delete/withdrawal' -and $ctx.Request.HttpMethod -eq 'POST') { Handle-Destructive $ctx 'withdrawal' }
    elseif ($path -eq '/api/delete/stale') { Handle-StaleDeposits $ctx }
    elseif ($path -eq '/api/delete/batch' -and $ctx.Request.HttpMethod -eq 'POST') { Handle-DeleteBatch $ctx }
    elseif ($path -eq '/fixid') { Send-File $ctx 'public\fix_ids.html' }
    elseif ($path -eq '/api/fixid' -and $ctx.Request.HttpMethod -eq 'POST') { Handle-Destructive $ctx 'fixid' }
    elseif ($path -eq '/postrestore') { Send-File $ctx 'public\postrestore.html' }
    elseif ($path -eq '/api/postrestore' -and $ctx.Request.HttpMethod -eq 'POST') { Handle-PostRestore $ctx }
    elseif ($path -eq '/unallocate') { Send-File $ctx 'public\unallocate.html' }
    elseif ($path -eq '/api/unallocate' -and $ctx.Request.HttpMethod -eq 'POST') { Handle-Destructive $ctx 'unallocate' }
    elseif ($path -eq '/tracking') { Send-File $ctx 'public\tracking.html' }
    elseif ($path -eq '/api/tracking') { Handle-Tracking $ctx }
    elseif ($path -eq '/messages') { Send-File $ctx 'public\messages.html' }
    elseif ($path -eq '/api/messages') { Handle-Messages $ctx }
    elseif ($path -eq '/api/messages/install' -and $ctx.Request.HttpMethod -eq 'POST') { Handle-InstallProc $ctx }
    elseif ($path -eq '/api/journal') { Handle-Journal $ctx }
    elseif ($path -eq '/theme.css') { Send-Bytes $ctx ([IO.File]::ReadAllBytes((Join-Path $root 'public\theme.css'))) 'text/css; charset=utf-8' }
    elseif ($path -eq '/theme.js') { Send-Bytes $ctx ([IO.File]::ReadAllBytes((Join-Path $root 'public\theme.js'))) 'text/javascript; charset=utf-8' }
    elseif ($path -eq '/progress.js') { Send-Bytes $ctx ([IO.File]::ReadAllBytes((Join-Path $root 'public\progress.js'))) 'text/javascript; charset=utf-8' }
    elseif ($path -eq '/deposit') { Send-File $ctx 'public\deposit.html' }
    elseif ($path -eq '/api/deposit') { Handle-Deposit $ctx }
    elseif ($path -eq '/bagcbs.js') { Send-Bytes $ctx ([IO.File]::ReadAllBytes((Join-Path $root 'public\bagcbs.js'))) 'text/javascript; charset=utf-8' }
    elseif ($path -eq '/api/bagcbs') { Handle-BagCbs $ctx }
    elseif ($path -eq '/barcode') { Send-File $ctx 'public\barcode.html' }
    elseif ($path -eq '/api/barcode') { Handle-Barcode $ctx }
    elseif ($path -eq '/api/barcode/list') { Handle-BarcodeList $ctx }
    elseif ($path -eq '/seals') { Send-File $ctx 'public\seals.html' }
    elseif ($path -eq '/api/seals') { Handle-Seals $ctx }
    elseif ($path -eq '/nnpallet') { Send-File $ctx 'public\nnpallet.html' }
    elseif ($path -eq '/nnpallet.js') { Send-Bytes $ctx ([IO.File]::ReadAllBytes((Join-Path $root 'public\nnpallet.js'))) 'text/javascript; charset=utf-8' }
    elseif ($path -eq '/vendor/xlsx.core.min.js') { Send-Bytes $ctx ([IO.File]::ReadAllBytes((Join-Path $root 'public\vendor\xlsx.core.min.js'))) 'text/javascript; charset=utf-8' }
    elseif ($path -eq '/dashboard') { Send-File $ctx 'public\dashboard.html' }
    elseif ($path -eq '/api/dashboard') { Handle-Dashboard $ctx }
    elseif ($path -eq '/api/summary') { Handle-DashSummary $ctx }
    elseif ($path -eq '/api/range') { Handle-DashRange $ctx }
    else { Send-Bytes $ctx ([Text.Encoding]::UTF8.GetBytes('Nao encontrado')) 'text/plain' 404 }
  }
  catch {
    $detail = $_.Exception.Message + ' | ' + $_.InvocationInfo.PositionMessage
    Write-Host "Erro: $detail" -ForegroundColor Red
    try { Send-Error $ctx ('Falha na consulta: ' + $detail) } catch {}
  }
}

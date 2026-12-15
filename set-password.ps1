# Muda a password da area "Alterar dados". Guarda so o hash (PBKDF2 + sal) em auth.json.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
function Plain($s) { $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s); try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) } }
$p1 = Plain (Read-Host 'Nova password' -AsSecureString)
$p2 = Plain (Read-Host 'Repete a password' -AsSecureString)
if ($p1 -cne $p2) { Write-Host 'As passwords nao coincidem.' -ForegroundColor Red; exit 1 }
if ($p1.Length -lt 8) { Write-Host 'Usa pelo menos 8 caracteres.' -ForegroundColor Red; exit 1 }
$salt = New-Object 'byte[]' 16
$rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $rng.GetBytes($salt); $rng.Dispose()
$iter = 200000
$kdf = New-Object System.Security.Cryptography.Rfc2898DeriveBytes($p1, $salt, $iter)
try { $h = $kdf.GetBytes(32) } finally { $kdf.Dispose() }
$json = "{`n  `"algorithm`": `"PBKDF2-HMAC-SHA1`",`n  `"iterations`": $iter,`n  `"salt`": `"" + [Convert]::ToBase64String($salt) + "`",`n  `"hash`": `"" + [Convert]::ToBase64String($h) + "`"`n}"
[IO.File]::WriteAllText((Join-Path $root 'auth.json'), $json, (New-Object Text.UTF8Encoding($false)))
Write-Host 'Password atualizada. Reinicia o servidor (start.bat) para terminar as sessoes abertas.' -ForegroundColor Green

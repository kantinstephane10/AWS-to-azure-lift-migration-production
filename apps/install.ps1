<powershell>
$ErrorActionPreference = 'Stop'
Install-WindowsFeature Web-Server,Web-Asp-Net45,Web-Mgmt-Console
Import-Module WebAdministration
$secret = (Get-SECSecretValue -SecretId '__ARN__' -Region us-east-1).SecretString | ConvertFrom-Json
$cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2
$cert.Import([Convert]::FromBase64String($secret.pfx),[string]$secret.password,18)
if (!$cert.HasPrivateKey) { throw 'Missing private key' }
$store = New-Object System.Security.Cryptography.X509Certificates.X509Store('My','LocalMachine')
$store.Open('ReadWrite')
$store.Add($cert)
$store.Close()
$hashes = @'
__HASHES__
'@
$ports = @{'2165_neon_carbon'=8441;'2162_stackcraft'=8442;'2164_compass'=8443}
foreach ($line in ($hashes.Trim() -split '\r?\n')) {
  $hash,$zip = $line.Trim() -split '\s+'
  $name = $zip.Replace('.zip','')
  $port = $ports[$name]
  $path = Join-Path $env:TEMP $zip
  Invoke-WebRequest -UseBasicParsing "https://www.tooplate.com/zip-templates/$zip" -OutFile $path
  if ((Get-FileHash $path).Hash -ne $hash) { throw 'Unexpected archive' }
  Expand-Archive $path C:\WebApps -Force
  $root = "C:\WebApps\$name"
  if (!(Test-Path "$root\index.html")) { throw 'Missing site' }
  Set-Content "$root\health.html" 'OK' -Encoding ASCII
  New-WebAppPool $name
  New-Website -Name $name -Port $port -Ssl -PhysicalPath $root -ApplicationPool $name
  (Get-WebBinding -Name $name -Protocol https).AddSslCertificate($cert.Thumbprint,'My')
}
Stop-Website 'Default Web Site'
New-NetFirewallRule -DisplayName 'Gateway HTTPS' -Direction Inbound -Protocol TCP -LocalPort 8441-8443 -RemoteAddress 10.10.1.0/24,10.10.2.0/24,10.20.1.0/24 -Action Allow
</powershell>

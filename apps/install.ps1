<powershell>
$ErrorActionPreference = 'Stop'
$features = Install-WindowsFeature Web-Server,Web-Static-Content,Web-Default-Doc,Web-Asp-Net45,Web-Mgmt-Console
if (!$features.Success) { throw 'IIS installation failed' }
Import-Module WebAdministration
$hashes = @'
__HASHES__
'@
$sites = @{
  '2165_neon_carbon' = @{ App = 'app1'; Port = 8081 }
  '2162_stackcraft' = @{ App = 'app2'; Port = 8082 }
  '2164_compass' = @{ App = 'app3'; Port = 8083 }
}
$landing = @'
<!doctype html><html lang="en"><head><meta charset="utf-8"><title>AWS to Azure migration lab</title></head><body><h1>Application migration lab</h1><p>Static HTTP demonstration only. Do not submit sensitive data.</p><ul><li><a href="/app1/">Neon Carbon</a></li><li><a href="/app2/">StackCraft</a></li><li><a href="/app3/">Compass Travel</a></li></ul></body></html>
'@
foreach ($line in ($hashes.Trim() -split '\r?\n')) {
  $hash,$zip = $line.Trim() -split '\s+'
  $name = $zip.Replace('.zip','')
  if (!$sites.ContainsKey($name)) { throw "Unknown site: $name" }
  $app = $sites[$name].App
  $port = $sites[$name].Port
  $path = Join-Path $env:TEMP $zip
  $stage = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
  $root = "C:\WebApps\$app-site"
  $appRoot = Join-Path $root $app
  try {
    for ($attempt = 1; $attempt -le 5; $attempt++) {
      try {
        Read-S3Object -BucketName '__ASSET_BUCKET__' -Key "migration/sites/$zip" -File $path -Region us-east-1 -ErrorAction Stop | Out-Null
        if ((Get-FileHash $path -Algorithm SHA256).Hash -ne $hash) { throw "Unexpected archive: $zip" }
        break
      } catch {
        if ($attempt -eq 5) { throw }
        Start-Sleep -Seconds (15 * $attempt)
      }
    }
    Expand-Archive $path $stage -Force
    $extracted = Join-Path $stage $name
    if (!(Test-Path "$extracted\index.html")) { throw "Missing site: $name" }
    New-Item -ItemType Directory -Path $appRoot -Force | Out-Null
    Copy-Item "$extracted\*" $appRoot -Recurse -Force
    # Preserve the full URL prefix on disk; HTML/CSS/JS relative references need no rewrite.
    # Remove the Cloudflare-only email link and disable demo data entry over cleartext HTTP.
    $index = Join-Path $appRoot 'index.html'
    $html = [System.IO.File]::ReadAllText($index)
    $html = $html -replace '<body>', "<body data-migration-app=`"$app`">"
    $html = $html -replace 'href="/cdn-cgi/l/email-protection[^"]*"', 'href="#contact"'
    $html = $html -replace '<span class="__cf_email__"[^>]*>.*?</span>', '<span>Demo contact - no email configured</span>'
    $html = $html -replace '<(input|textarea)(?=\s|>)', '<$1 disabled'
    $html = $html -replace '<button class="btn-submit" type="button">Send Message</button>', '<button class="btn-submit" type="button" disabled>Demo only</button>'
    $html = $html -replace '<button type="button">Join</button>', '<button type="button" disabled>Demo only</button>'
    [System.IO.File]::WriteAllText($index, $html, [System.Text.UTF8Encoding]::new($false))
    Set-Content "$appRoot\health.html" "OK $app" -Encoding ASCII
    Set-Content "$root\index.html" $landing -Encoding UTF8
    if (!(Test-Path "IIS:\AppPools\$app")) { New-WebAppPool $app | Out-Null }
    & icacls.exe $root /grant '*S-1-5-17:(OI)(CI)(RX)' "IIS AppPool\${app}:(OI)(CI)(RX)" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "ACL setup failed: $app" }
    if (!(Test-Path "IIS:\Sites\$app")) {
      New-Website -Name $app -Port $port -PhysicalPath $root -ApplicationPool $app | Out-Null
    }
    if ((Get-Website -Name $app).State -ne 'Started') { Start-Website -Name $app }
    $health = Invoke-WebRequest -UseBasicParsing "http://localhost:$port/$app/health.html"
    if ($health.StatusCode -ne 200 -or $health.Content.Trim() -ne "OK $app") { throw "Health check failed: $app" }
  } finally {
    Remove-Item $path,$stage -Recurse -Force -ErrorAction SilentlyContinue
  }
}
if ((Get-Website -Name 'Default Web Site').State -eq 'Started') { Stop-Website 'Default Web Site' }
Get-NetFirewallRule -DisplayName 'Gateway HTTP lab' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName 'Gateway HTTP lab' -Direction Inbound -Protocol TCP -LocalPort 8081-8083 -RemoteAddress 10.10.1.0/24,10.10.2.0/24,10.20.1.0/24 -Action Allow
</powershell>

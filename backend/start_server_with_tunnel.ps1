$ErrorActionPreference = "Continue"
$BackendDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $BackendDir

$PythonExe = Join-Path $BackendDir ".venv\Scripts\python.exe"
$CloudflaredExe = Join-Path $BackendDir "bin\cloudflared.exe"
$TunnelLog = Join-Path $BackendDir "cloudflared_tunnel.log"
Remove-Item -Force -ErrorAction SilentlyContinue $TunnelLog

Write-Host "[1/3] Starting FastAPI + yt-dlp + FFmpeg on 0.0.0.0:8090..."
$uvicornProc = Start-Process -FilePath $PythonExe -ArgumentList "-m","uvicorn","main:app","--host","0.0.0.0","--port","8090","--proxy-headers","--forwarded-allow-ips=127.0.0.1" -NoNewWindow -PassThru

if (Test-Path $CloudflaredExe) {
    Write-Host "[2/3] Starting Cloudflare HTTPS Tunnel..."
    $cfProc = Start-Process -FilePath $CloudflaredExe -ArgumentList "tunnel","--no-autoupdate","--url","http://127.0.0.1:8090","--logfile",$TunnelLog -NoNewWindow -PassThru
    $tunnelUrl = $null
    for ($i = 0; $i -lt 25; $i++) {
        Start-Sleep -Seconds 1
        if (Test-Path $TunnelLog) {
            $match = Select-String -Path $TunnelLog -Pattern "https://[a-z0-9\-]+\.trycloudflare\.com" | Select-Object -First 1
            if ($match) {
                $tunnelUrl = $match.Matches[0].Value
                break
            }
        }
    }
    if ($tunnelUrl) {
        Write-Host "[3/3] Active HTTPS Tunnel: $tunnelUrl"
        $jsonPayload = (@{ tunnel_url = $tunnelUrl; updated_at = (Get-Date).ToString("o") } | ConvertTo-Json -Compress)
        $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($jsonPayload))
        $existingSha = (& cmd.exe /c "gh api repos/abdulaziz-alharbi461/idarat-almalafat-ios/contents/endpoint.json?ref=tunnel-config --jq .sha 2>nul")
        if ($LASTEXITCODE -eq 0 -and $existingSha) {
            & cmd.exe /c "gh api -X PUT repos/abdulaziz-alharbi461/idarat-almalafat-ios/contents/endpoint.json -f message=`"chore: update live tunnel endpoint`" -f branch=tunnel-config -f content=$b64 -f sha=$($existingSha.Trim()) >nul 2>&1"
        }
    }
}

Wait-Process -Id $uvicornProc.Id

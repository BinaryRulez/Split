<#
    Installs or updates Split for Windows for the current user (no administrator rights needed).

        irm https://raw.githubusercontent.com/BinaryRulez/Split/main/install.ps1 | iex

    Downloads Split.exe from the latest GitHub release, checks its SHA-256 and runs it with --install.
    On macOS, use install.sh instead (see the README).
#>
& {
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $repo = 'BinaryRulez/Split'
    $headers = @{ 'User-Agent' = 'Split-installer' }

    Write-Host 'Split: looking for the latest release...'
    $release = Invoke-RestMethod -UseBasicParsing -Headers $headers -Uri "https://api.github.com/repos/$repo/releases/latest"
    $exeAsset = $release.assets | Where-Object { $_.name -eq 'Split.exe' } | Select-Object -First 1
    $sumAsset = $release.assets | Where-Object { $_.name -eq 'SHA256SUMS.txt' } | Select-Object -First 1
    if (-not $exeAsset) { throw "Release $($release.tag_name) has no Split.exe." }

    $dir = Join-Path $env:TEMP 'Split-setup'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $exe = Join-Path $dir "Split-$($release.tag_name).exe"

    Write-Host "Downloading Split $($release.tag_name)..."
    Invoke-WebRequest -UseBasicParsing -Headers $headers -Uri $exeAsset.browser_download_url -OutFile $exe

    if ($sumAsset) {
        $sums = (Invoke-WebRequest -UseBasicParsing -Headers $headers -Uri $sumAsset.browser_download_url).Content
        if ($sums -is [byte[]]) { $sums = [Text.Encoding]::UTF8.GetString($sums) }
        $line = $sums -split "`n" | Where-Object { $_ -match '\s\*?Split\.exe\s*$' } | Select-Object -First 1
        if (-not $line) { Remove-Item $exe -Force; throw 'SHA256SUMS.txt does not list Split.exe.' }
        $expected = ($line.Trim() -split '\s+')[0]
        $actual = (Get-FileHash -Algorithm SHA256 $exe).Hash
        if ($expected -ne $actual) { Remove-Item $exe -Force; throw 'Checksum mismatch: the download is corrupted. Please try again.' }
    }

    Write-Host 'Installing...'
    # Not "Start-Process -Wait": it would also wait for Split itself, which keeps running in the notification area.
    $p = Start-Process -FilePath $exe -ArgumentList '--install' -PassThru
    $null = $p.Handle   # keeps the handle so ExitCode is available after the process ends
    if (-not $p.WaitForExit(120000)) { throw 'The installer did not finish within 2 minutes.' }
    if ($p.ExitCode -ne 0) { throw "The installer failed (exit code $($p.ExitCode)). See $env:LOCALAPPDATA\Programs\Split\Split.log" }
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "Split $($release.tag_name) is installed and running: its icon is near the clock. Ctrl + Alt + S splits your windows." -ForegroundColor Green
}

param(
    [string]$Distro = "Ubuntu-26.04",
    [int]$LocalPort = 8765,
    [int]$DevicePort = 8765
)

$ErrorActionPreference = "Stop"

$udid = (& wsl.exe -d $Distro -- bash -lc "ideviceinfo -k UniqueDeviceID" 2>$null | Out-String).Trim()
if (-not $udid) {
    throw "iPhone is not visible to WSL. Run 'usbipd list' and attach the Apple device first."
}

Write-Host "iPhone: $udid"
Write-Host "Open:   http://127.0.0.1:$LocalPort/"
Write-Host "Enter the token shown in MoneyNote: Settings > Debug Bridge."
Write-Host "Press Ctrl+C to stop forwarding."

$command = 'export PATH="$HOME/.local/share/swiftly/bin:$HOME/.local/bin:$PATH"; exec iproxy -s 127.0.0.1 -u {0} {1}:{2}' -f $udid, $LocalPort, $DevicePort
& wsl.exe -d $Distro -- bash -lc $command

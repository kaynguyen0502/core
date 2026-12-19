# Quản lý máy chủ SmartLab: xem trạng thái, khởi động, dừng, khởi động lại các dịch vụ.
# Chạy: nhấp đúp QuanLySmartLab.cmd (tự xin quyền Administrator)
#   hoặc: QuanLySmartLab.cmd status | start | stop | restart | restart-web
param([string]$Action = "")

$ErrorActionPreference = "Continue"
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
$Root = $PSScriptRoot
$Logs = Join-Path $Root "logs"

# Thứ tự khởi động (dừng thì ngược lại)
$Order = @("SmartLab-MQTT", "SmartLab-Zigbee2MQTT", "SmartLab-Worker", "SmartLab-XNBridge", "SmartLab-XNLog", "SmartLab-Web")
$Names = @{
    "SmartLab-MQTT"        = "Máy chủ tin nhắn MQTT"
    "SmartLab-Zigbee2MQTT" = "Zigbee2MQTT (cảm biến)"
    "SmartLab-Worker"      = "Tiến trình nền (cảnh báo, sổ ISO, sao lưu)"
    "SmartLab-XNBridge"    = "Cầu nối máy xét nghiệm"
    "SmartLab-XNLog"       = "Đọc log máy xét nghiệm"
    "SmartLab-Web"         = "Dashboard / trang web"
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-Svcs {
    $all = @(Get-Service -Name "SmartLab-*" -ErrorAction SilentlyContinue)
    $known = foreach ($n in $Order) { $all | Where-Object Name -eq $n }
    $extra = $all | Where-Object { $Order -notcontains $_.Name } | Sort-Object Name
    return @($known) + @($extra)
}

function Get-WebPort {
    $p = (& nssm get SmartLab-Web AppParameters 2>$null) -join " "
    if ($p -match '--port\s+(\d+)') { return [int]$Matches[1] }
    return 8000
}

function Show-Status {
    Write-Host ""
    Write-Host ("{0,-24} {1,-12} {2}" -f "Dịch vụ", "Trạng thái", "Mô tả") -ForegroundColor Cyan
    foreach ($s in Get-Svcs) {
        $color = switch ($s.Status) { "Running" { "Green" } "Stopped" { "Red" } default { "Yellow" } }
        $vn = switch ($s.Status) { "Running" { "Đang chạy" } "Stopped" { "Đã dừng" } default { "$($s.Status)" } }
        Write-Host ("{0,-24} " -f $s.Name) -NoNewline
        Write-Host ("{0,-12} " -f $vn) -ForegroundColor $color -NoNewline
        Write-Host $Names[$s.Name]
    }
    $port = Get-WebPort
    try {
        $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 5 "http://127.0.0.1:$port/api/status"
        $j = $r.Content | ConvertFrom-Json
        Write-Host "`nDashboard trả lời bình thường – phiên bản $($j.version), $($j.total) điểm đo." -ForegroundColor Green
        if ($j.backup) {
            if ($j.backup.error) { Write-Host "Sao lưu gần nhất LỖI: $($j.backup.error)" -ForegroundColor Red }
            elseif ($j.backup.last_ok) { Write-Host "Sao lưu gần nhất: $($j.backup.last_ok.Substring(0,16).Replace('T',' ')) – $($j.backup.file)" }
            else { Write-Host "Chưa có bản sao lưu nào." -ForegroundColor Yellow }
        }
    } catch {
        Write-Host "`nDashboard (cổng $port) chưa trả lời." -ForegroundColor Yellow
    }
}

function Wait-State($name, $state, $sec = 30) {
    for ($i = 0; $i -lt $sec; $i++) {
        if ((Get-Service $name -ErrorAction SilentlyContinue).Status -eq $state) { return $true }
        Start-Sleep -Seconds 1
    }
    return $false
}

function Show-LogTail($name, $lines = 15) {
    $log = Join-Path $Logs "$name.log"
    if (Test-Path $log) {
        Write-Host "    Nhật ký gần nhất ($log):" -ForegroundColor Yellow
        Get-Content $log -Tail $lines -Encoding UTF8 | ForEach-Object { Write-Host "      $_" }
    }
}

function Start-All {
    foreach ($s in Get-Svcs) {
        if ($s.Status -eq "Running") { Write-Host "  $($s.Name): đang chạy"; continue }
        Write-Host "  Khởi động $($s.Name)..." -NoNewline
        & nssm start $s.Name *> $null
        if (Wait-State $s.Name "Running" 30) { Write-Host " xong" -ForegroundColor Green }
        else { Write-Host " KHÔNG CHẠY ĐƯỢC" -ForegroundColor Red; Show-LogTail $s.Name }
    }
}

function Stop-All {
    $list = @(Get-Svcs)
    [array]::Reverse($list)
    foreach ($s in $list) {
        if ($s.Status -eq "Stopped") { Write-Host "  $($s.Name): đã dừng"; continue }
        Write-Host "  Dừng $($s.Name)..." -NoNewline
        & nssm stop $s.Name *> $null
        if (Wait-State $s.Name "Stopped" 30) { Write-Host " xong" -ForegroundColor Green }
        else { Write-Host " chưa dừng hẳn (trạng thái: $((Get-Service $s.Name).Status))" -ForegroundColor Yellow }
    }
}

function Restart-One($name) {
    Write-Host "  Khởi động lại $name..." -NoNewline
    & nssm restart $name *> $null
    if (Wait-State $name "Running" 30) { Write-Host " xong" -ForegroundColor Green }
    else { Write-Host " KHÔNG CHẠY ĐƯỢC" -ForegroundColor Red; Show-LogTail $name }
}

function Show-Logs {
    $svcs = @(Get-Svcs)
    for ($i = 0; $i -lt $svcs.Count; $i++) { Write-Host ("  {0}. {1}" -f ($i + 1), $svcs[$i].Name) }
    $k = Read-Host "Xem nhật ký dịch vụ số"
    if ($k -match '^\d+$' -and [int]$k -ge 1 -and [int]$k -le $svcs.Count) { Show-LogTail $svcs[[int]$k - 1].Name 40 }
}

function Confirm-Yes($text) {
    return (Read-Host "$text (c/k)") -match '^[cCyY]'
}

if (-not (Test-Admin)) {
    Write-Host "Cần chạy bằng quyền Administrator (nhấp đúp QuanLySmartLab.cmd)." -ForegroundColor Red
    exit 1
}
if (-not (Get-Command nssm -ErrorAction SilentlyContinue)) {
    Write-Host "Không tìm thấy nssm. Hãy chạy lại bộ cài SmartLab." -ForegroundColor Red
    exit 1
}
if (@(Get-Svcs).Count -eq 0) {
    Write-Host "Máy này chưa có dịch vụ SmartLab nào." -ForegroundColor Red
    exit 1
}

switch ($Action.ToLower()) {
    "status"      { Show-Status; exit 0 }
    "start"       { Start-All; Show-Status; exit 0 }
    "stop"        { Stop-All; Show-Status; exit 0 }
    "restart"     { Stop-All; Start-All; Show-Status; exit 0 }
    "restart-web" { Restart-One "SmartLab-Web"; Show-Status; exit 0 }
}

while ($true) {
    Clear-Host
    Write-Host "================ QUẢN LÝ MÁY CHỦ SMARTLAB ================" -ForegroundColor Cyan
    Write-Host "Thư mục: $Root"
    Show-Status
    Write-Host ""
    Write-Host " 1. Khởi động tất cả"
    Write-Host " 2. Dừng tất cả  (ngừng giám sát và cảnh báo!)"
    Write-Host " 3. Khởi động lại tất cả"
    Write-Host " 4. Khởi động lại riêng dashboard (trang web treo / không vào được)"
    Write-Host " 5. Khởi động lại riêng Zigbee2MQTT (cảm biến mất tín hiệu hàng loạt)"
    Write-Host " 6. Mở dashboard trên máy này"
    Write-Host " 7. Xem nhật ký một dịch vụ"
    Write-Host " 8. Mở thư mục sao lưu"
    Write-Host " 0. Thoát"
    $c = Read-Host "`nChọn"
    switch ($c) {
        "1" { Start-All }
        "2" { if (Confirm-Yes "Dừng hết sẽ NGỪNG giám sát và cảnh báo. Chắc chắn?") { Stop-All } }
        "3" { if (Confirm-Yes "Khởi động lại tất cả (mất giám sát khoảng 1 phút)?") { Stop-All; Start-All } }
        "4" { Restart-One "SmartLab-Web" }
        "5" { Restart-One "SmartLab-Zigbee2MQTT" }
        "6" { Start-Process "http://127.0.0.1:$(Get-WebPort)/tv" }
        "7" { Show-Logs }
        "8" { $b = Join-Path $Root "backup"; if (Test-Path $b) { Start-Process explorer.exe $b } else { Write-Host "Chưa có thư mục $b" -ForegroundColor Yellow } }
        "0" { exit 0 }
    }
    Read-Host "`nNhấn Enter để quay lại"
}

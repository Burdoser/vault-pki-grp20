# ===========================================================================
#  GROUPE 20 - Preparation de l'environnement a deux VM (poste Windows)
#
#  A executer sur le PC hote, VM ETEINTES :
#
#      powershell -ExecutionPolicy Bypass -File prepare-host-only.ps1
#
#  Ajoute un second adaptateur reseau "Custom: VMnet1" (Host-Only) aux deux VM.
#  Un fichier .vmx.bak est cree avant toute modification.
# ===========================================================================

$ErrorActionPreference = 'Stop'

$vmrun = 'C:\Program Files\VMware\VMware Workstation\vmrun.exe'
$vms = @(
    @{ Label = 'Serveur'; Vmx = 'C:\Users\PureSoul\Documents\Virtual Machines\Ubuntu 64-bit\Ubuntu 64-bit.vmx' },
    @{ Label = 'Client';  Vmx = 'C:\Users\PureSoul\Documents\Virtual Machines\Ubuntu 64-bit (2)\Ubuntu 64-bit (2).vmx' }
)

Write-Host ''
Write-Host '=== GROUPE 20 : adaptateur Host-Only ===' -ForegroundColor Cyan
Write-Host ''

# 1. Aucune VM ne doit tourner
$list = & $vmrun list 2>$null
$running = @($list | Where-Object { $_ -like '*.vmx' })
if ($running.Count -gt 0) {
    Write-Host '[xx] Des VM sont allumees. Les eteindre puis relancer :' -ForegroundColor Red
    $running | ForEach-Object { Write-Host "     $_" }
    exit 1
}
Write-Host '[ok] aucune VM en cours d execution' -ForegroundColor Green

# 2. Le reseau VMnet1 doit exister (le nom de l'adaptateur varie selon la locale)
$vmnet = Get-NetAdapter -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -eq 'VMnet1' -or $_.InterfaceDescription -like '*for VMnet1*' }
if (-not $vmnet) {
    Write-Host ''
    Write-Host '[!!] L adaptateur VMnet1 est absent.' -ForegroundColor Yellow
    Write-Host '     VMware Workstation > Edit > Virtual Network Editor > Change Settings'
    Write-Host '     > Add Network > VMnet1 > type Host-only > 192.168.56.0/24 > Apply'
    Write-Host ''
    Write-Host '     Relancer ce script ensuite.'
    exit 1
}
Write-Host "[ok] VMnet1 detecte : $($vmnet.Name) ($($vmnet.Status))" -ForegroundColor Green

# 3. Ajout de l'adaptateur ethernet1 sur chaque VM
foreach ($vm in $vms) {
    Write-Host ''
    Write-Host "--- $($vm.Label)" -ForegroundColor Cyan

    if (-not (Test-Path -LiteralPath $vm.Vmx)) {
        Write-Host "    [!!] fichier introuvable : $($vm.Vmx)" -ForegroundColor Yellow
        continue
    }

    $raw = Get-Content -LiteralPath $vm.Vmx -Raw
    if ($raw -match 'ethernet1\.present\s*=\s*"TRUE"') {
        Write-Host '    [ok] ethernet1 deja configure' -ForegroundColor Green
        continue
    }

    $backup = "$($vm.Vmx).bak"
    if (-not (Test-Path -LiteralPath $backup)) {
        Copy-Item -LiteralPath $vm.Vmx -Destination $backup
        Write-Host "    sauvegarde : $backup"
    }

    $block = @(
        '',
        '# Groupe 20 : second adaptateur Host-Only',
        'ethernet1.present = "TRUE"',
        'ethernet1.connectionType = "custom"',
        'ethernet1.vnet = "VMnet1"',
        'ethernet1.virtualDev = "e1000"',
        'ethernet1.addressType = "generated"'
    )
    Add-Content -LiteralPath $vm.Vmx -Value $block
    Write-Host '    [ok] adaptateur Host-Only ajoute' -ForegroundColor Green
}

Write-Host ''
Write-Host '=== Etapes suivantes ===' -ForegroundColor Cyan
Write-Host '  1. Demarrer la VM Serveur, puis dans un terminal :'
Write-Host '       nmcli -t -f NAME,DEVICE con show'
Write-Host '       sudo nmcli con mod "<connexion>" ipv4.method manual \'
Write-Host '            ipv4.addresses 192.168.56.102/24 ipv4.never-default yes'
Write-Host '       sudo nmcli con up "<connexion>"'
Write-Host ''
Write-Host '  2. Demarrer la VM Client et repeter avec 192.168.56.101/24'
Write-Host ''
Write-Host '  3. Sur la VM Client :'
Write-Host '       scp kali@192.168.56.102:/home/kali/setup-client.sh ~/'
Write-Host '       sudo bash ~/setup-client.sh 192.168.56.102'
Write-Host '       bash demo-client.sh 192.168.56.102'
Write-Host ''

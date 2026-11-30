$vmUser = 'kali'
$vmHost = '192.168.51.129'
$localScript = Join-Path $PSScriptRoot 'setup-all.sh'

Write-Host ''
Write-Host '=== GROUPE 20 - Installation sur la VM Serveur ===' -ForegroundColor Cyan
Write-Host ''

if (-not (Test-Path -LiteralPath $localScript)) {
    Write-Host "[xx] script introuvable : $localScript" -ForegroundColor Red
    Read-Host 'Entree pour fermer'
    exit 1
}

Write-Host "[1/3] Copie du script vers ${vmUser}@${vmHost} ..." -ForegroundColor Yellow
& scp -o BatchMode=yes $localScript "${vmUser}@${vmHost}:/home/${vmUser}/setup-all.sh"
if ($LASTEXITCODE -ne 0) {
    Write-Host '[xx] scp a echoue. Verifier que la VM est allumee et joignable.' -ForegroundColor Red
    Read-Host 'Entree pour fermer'
    exit 1
}

Write-Host ''
Write-Host '[2/3] Verification du mot de passe sudo (a taper maintenant) ...' -ForegroundColor Yellow
Write-Host ''
& ssh -t $vmUser@$vmHost "sudo -v"
if ($LASTEXITCODE -ne 0) {
    Write-Host ''
    Write-Host '[xx] Mot de passe sudo refuse ou expire. Relancer ce script.' -ForegroundColor Red
    Read-Host 'Entree pour fermer'
    exit 1
}

Write-Host ''
Write-Host '[3/3] Installation en cours (cela peut prendre 10-20 minutes) ...' -ForegroundColor Yellow
Write-Host ''
& ssh -t $vmUser@$vmHost "sudo bash /home/$vmUser/setup-all.sh 2>&1 | sudo tee /home/$vmUser/setup.log"
$code = $LASTEXITCODE

Write-Host ''
if ($code -eq 0) {
    Write-Host '=== TERMINE AVEC SUCCES ===' -ForegroundColor Green
} else {
    Write-Host "=== FIN AVEC ERREUR (code $code) ===" -ForegroundColor Red
    Write-Host 'Dernieres lignes du journal :' -ForegroundColor Yellow
    & ssh -o BatchMode=yes $vmUser@$vmHost "tail -30 /home/$vmUser/setup.log"
}
Write-Host ''
Read-Host 'Appuyez sur Entree pour fermer cette fenetre'

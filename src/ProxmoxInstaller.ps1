<#
.SYNOPSIS
    Installeur Windows de Proxmox VE dans Hyper-V.

.DESCRIPTION
    Assistant graphique qui telecharge l'ISO officielle de Proxmox VE, pose les
    questions de l'installeur Proxmox (licence, disque, localisation, mot de
    passe, reseau), cree la VM Hyper-V et pilote l'installation automatique,
    puis configure Proxmox pour Hyper-V.
    Mode "natif" : la VM demarre simplement sur l'ISO et l'installeur officiel
    s'ouvre dans la console.

    .\ProxmoxInstaller.ps1                       assistant graphique
    .\ProxmoxInstaller.ps1 -Config x.json        assistant pre-rempli
    .\ProxmoxInstaller.ps1 -Config x.json -Unattended   sans interface
    .\ProxmoxInstaller.ps1 -DryRun -OutDir dir   genere answer.toml + answer.vhd, sans Hyper-V
    .\ProxmoxInstaller.ps1 -Render dir           captures des pages (tests)
    .\ProxmoxInstaller.ps1 -Remove Proxmox       supprime la VM, ses disques et ses fichiers de travail
    .\ProxmoxInstaller.ps1 -Configure Proxmox    configure pour Hyper-V une VM installée en mode natif (mot de passe root)
#>
[CmdletBinding()]
param(
    [string]$Config,
    [switch]$Unattended,
    [switch]$DryRun,
    [string]$OutDir,
    [string]$Render,
    [string]$Remove,
    [string]$Configure
)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $Here 'lib\Engine.ps1')

$S = Get-PveDefaults
if ($Config) {
    $j = Get-Content $Config -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($p in $j.PSObject.Properties) { $S[$p.Name] = $p.Value }
}

# ------------------------------------------------------------------ dry run
if ($DryRun) {
    if (-not $OutDir) { $OutDir = Join-Path $env:TEMP 'pvehv-dryrun' }
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $errs = Test-PveSettings $S
    if ($errs.Count) { $errs | ForEach-Object { Write-Host "ERREUR: $_" -ForegroundColor Red }; exit 1 }
    $key = New-PveSshKey (Join-Path $OutDir 'ssh')
    $toml = New-PveAnswerToml $S (Get-Content "$key.pub" -Raw)
    [IO.File]::WriteAllText((Join-Path $OutDir 'answer.toml'), $toml)
    . (Join-Path $Here 'lib\AnswerDisk.ps1')
    New-AnswerVhd -Path (Join-Path $OutDir 'answer.vhd') -Files @{ 'answer.toml' = [Text.Encoding]::UTF8.GetBytes($toml) }
    Write-Host "answer.toml, answer.vhd et cle SSH ecrits dans $OutDir"
    $pre = Test-PvePrereqs
    $pre.GetEnumerator() | ForEach-Object { '{0,-15} {1}' -f $_.Key, ($_.Value -join ', ') }
    exit 0
}

# ------------------------------------------------------------------ elevation
$pre = Test-PvePrereqs
if (-not $Render -and -not $pre.Admin) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', "`"$($MyInvocation.MyCommand.Path)`"")
    if ($Config) { $argList += @('-Config', "`"$Config`"") }
    if ($Unattended) { $argList += '-Unattended' }
    if ($Remove) { $argList += @('-Remove', "`"$Remove`""); $Unattended = $true }
    if ($Configure) { $argList += @('-Configure', "`"$Configure`""); $Unattended = $true }
    $style = if ($Unattended) { 'Normal' } else { 'Hidden' }
    if (-not $Unattended) { $argList = @('-WindowStyle', 'Hidden') + $argList }
    Start-Process powershell.exe -Verb RunAs -WindowStyle $style -ArgumentList $argList
    exit 0
}

$logDir = Join-Path $env:LOCALAPPDATA 'ProxmoxHV'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$script:PveLogFile = Join-Path $logDir ('install-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

# Small modal dialog asking for the root password; $null if cancelled.
function Show-PvePasswordDialog([string]$Message) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $d = New-Object Windows.Forms.Form
    $d.Text = 'Proxmox VE - configuration pour Hyper-V'; $d.FormBorderStyle = 'FixedDialog'; $d.StartPosition = 'CenterScreen'
    $d.MaximizeBox = $false; $d.MinimizeBox = $false; $d.TopMost = $true; $d.ClientSize = New-Object Drawing.Size(460, 175)
    $d.Font = New-Object Drawing.Font('Segoe UI', 9.5)
    $ico = Join-Path $Here 'proxmox.ico'; if (Test-Path $ico) { $d.Icon = New-Object Drawing.Icon($ico) }
    $l = New-Object Windows.Forms.Label; $l.Text = $Message; $l.SetBounds(15, 12, 430, 22); $d.Controls.Add($l)
    $t = New-Object Windows.Forms.TextBox; $t.UseSystemPasswordChar = $true; $t.SetBounds(15, 38, 430, 24); $d.Controls.Add($t)
    $n = New-Object Windows.Forms.Label; $n.ForeColor = [Drawing.Color]::DimGray; $n.SetBounds(15, 68, 430, 50)
    $n.Text = "Utilisé une seule fois pour installer la clé SSH de l'installeur dans Proxmox, puis oublié. Ensuite : intégration Hyper-V, réseau (DHCP sur le Default Switch), pont NAT vmbr1, dépôts, mise à jour (~3 min)."
    $d.Controls.Add($n)
    $ok = New-Object Windows.Forms.Button; $ok.Text = 'Configurer'; $ok.SetBounds(245, 132, 100, 30); $ok.DialogResult = 'OK'
    $no = New-Object Windows.Forms.Button; $no.Text = 'Plus tard'; $no.SetBounds(350, 132, 95, 30); $no.DialogResult = 'Cancel'
    $d.Controls.AddRange(@($ok, $no)); $d.AcceptButton = $ok; $d.CancelButton = $no
    $d.Add_Shown({ $t.Focus() })
    $r = $d.ShowDialog(); $pw = $t.Text; $d.Dispose()
    if ($r -eq 'OK' -and $pw) { return $pw } else { return $null }
}

if ($Configure) {
    Import-Module Hyper-V
    $S.VMName = $Configure
    try {
        $url = Invoke-PveConfigure $S $Here { param($m) Show-PvePasswordDialog $m }
        if ($url) { Write-Host "`nProxmox VE est configuré pour Hyper-V : $url" -ForegroundColor Green }
    } catch { Write-Host "`nÉchec : $($_.Exception.Message)" -ForegroundColor Red }
    Write-Host 'Appuyez sur Entrée pour fermer.'; [void](Read-Host)
    exit 0
}

if ($Remove) {
    Import-Module Hyper-V
    Remove-PveVM $Remove
    Write-Host 'Terminé. Appuyez sur Entrée pour fermer.'; [void](Read-Host)
    exit 0
}

if ($Unattended) {
    $errs = Test-PveSettings $S
    if ($errs.Count) { $errs | ForEach-Object { Write-Host "ERREUR: $_" -ForegroundColor Red }; exit 1 }
    if (-not $pre.Ready) { Write-Host 'Prérequis non remplis (Hyper-V, administrateur, OpenSSH).' -ForegroundColor Red; exit 1 }
    if ($S.Mode -eq 'native') { Install-PveNative $S $Here } else { Install-PveAuto $S $Here }
    exit 0
}

# ------------------------------------------------------------------ UI
# Hide the PowerShell console behind the wizard (-WindowStyle Hidden can still flash it).
if (-not $Render) {
    Add-Type -Namespace PveHv -Name Win32 -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);
'@
    [void][PveHv.Win32]::ShowWindow([PveHv.Win32]::GetConsoleWindow(), 0)
    # Own taskbar group instead of PowerShell's.
    [void][PveHv.Win32]::SetCurrentProcessExplicitAppUserModelID('ProxmoxHV.Installer')
}
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$orange = [Drawing.Color]::FromArgb(229, 112, 0)
$fontN = New-Object Drawing.Font('Segoe UI', 9.5)
$fontB = New-Object Drawing.Font('Segoe UI', 9.5, [Drawing.FontStyle]::Bold)
$fontT = New-Object Drawing.Font('Segoe UI Semibold', 15)

$form = New-Object Windows.Forms.Form
$form.Text = 'Proxmox VE pour Hyper-V - Installation'
$form.ClientSize = New-Object Drawing.Size(900, 600)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'; $form.MaximizeBox = $false
$form.Font = $fontN; $form.BackColor = [Drawing.Color]::White
$ico = Join-Path $Here 'proxmox.ico'
if (Test-Path $ico) { $form.Icon = New-Object Drawing.Icon($ico); $form.ShowIcon = $true }

$side = New-Object Windows.Forms.Panel
$side.SetBounds(0, 0, 210, 600); $side.BackColor = [Drawing.Color]::FromArgb(36, 36, 36)
$form.Controls.Add($side)
$brand = New-Object Windows.Forms.Label
$brand.Text = "PROXMOX VE`npour Hyper-V"; $brand.ForeColor = $orange
$brand.Font = New-Object Drawing.Font('Segoe UI', 13, [Drawing.FontStyle]::Bold)
$brand.SetBounds(18, 18, 190, 60); $side.Controls.Add($brand)

$content = New-Object Windows.Forms.Panel
$content.SetBounds(230, 20, 650, 500); $form.Controls.Add($content)

$btnBack = New-Object Windows.Forms.Button; $btnBack.Text = '< Précédent'; $btnBack.SetBounds(560, 550, 100, 32)
$btnNext = New-Object Windows.Forms.Button; $btnNext.Text = 'Suivant >'; $btnNext.SetBounds(670, 550, 100, 32)
$btnCancel = New-Object Windows.Forms.Button; $btnCancel.Text = 'Annuler'; $btnCancel.SetBounds(780, 550, 100, 32)
$btnNext.BackColor = $orange; $btnNext.ForeColor = [Drawing.Color]::White; $btnNext.FlatStyle = 'Flat'
$form.Controls.AddRange(@($btnBack, $btnNext, $btnCancel))

function New-Page([string]$title, [string]$subtitle) {
    $p = New-Object Windows.Forms.Panel; $p.SetBounds(0, 0, 650, 500); $p.Visible = $false
    $t = New-Object Windows.Forms.Label; $t.Text = $title; $t.Font = $fontT; $t.SetBounds(0, 0, 650, 34); $p.Controls.Add($t)
    if ($subtitle) {
        $s = New-Object Windows.Forms.Label; $s.Text = $subtitle; $s.ForeColor = [Drawing.Color]::DimGray
        $s.SetBounds(0, 38, 650, 44); $p.Controls.Add($s)
    }
    $content.Controls.Add($p)
    return $p
}
function Add-Label($page, [string]$text, [int]$y, [int]$x = 0, [int]$w = 190) {
    $l = New-Object Windows.Forms.Label; $l.Text = $text; $l.SetBounds($x, $y + 3, $w, 22); $page.Controls.Add($l); return $l
}
function Add-Text($page, [string]$label, [int]$y, [string]$value, [int]$w = 300, [switch]$Password) {
    Add-Label $page $label $y | Out-Null
    $t = New-Object Windows.Forms.TextBox; $t.SetBounds(200, $y, $w, 24); $t.Text = $value
    if ($Password) { $t.UseSystemPasswordChar = $true }
    $page.Controls.Add($t); return $t
}
function Add-Combo($page, [string]$label, [int]$y, $items, [string]$value, [int]$w = 300, [switch]$Editable) {
    Add-Label $page $label $y | Out-Null
    $c = New-Object Windows.Forms.ComboBox; $c.SetBounds(200, $y, $w, 24)
    $c.DropDownStyle = if ($Editable) { 'DropDown' } else { 'DropDownList' }
    foreach ($i in $items) { [void]$c.Items.Add($i) }
    if ($Editable) { $c.Text = $value } elseif ($c.Items.Contains($value)) { $c.SelectedItem = $value } elseif ($c.Items.Count) { $c.SelectedIndex = 0 }
    $page.Controls.Add($c); return $c
}
function Add-Num($page, [string]$label, [int]$y, [int]$min, [int]$max, [int]$value, [string]$unit) {
    Add-Label $page $label $y | Out-Null
    $n = New-Object Windows.Forms.NumericUpDown; $n.SetBounds(200, $y, 90, 24)
    $n.Minimum = $min; $n.Maximum = $max; $n.Value = [math]::Min($max, [math]::Max($min, $value))
    $page.Controls.Add($n)
    if ($unit) { Add-Label $page $unit $y 298 120 | Out-Null }
    return $n
}
function Add-Check($page, [string]$text, [int]$y, [bool]$value, [int]$x = 0) {
    $c = New-Object Windows.Forms.CheckBox; $c.Text = $text; $c.SetBounds($x, $y, 620, 24); $c.Checked = $value
    $page.Controls.Add($c); return $c
}
function Add-Note($page, [string]$text, [int]$y, [int]$h = 40) {
    $l = New-Object Windows.Forms.Label; $l.Text = $text; $l.ForeColor = [Drawing.Color]::DimGray
    $l.SetBounds(0, $y, 640, $h); $page.Controls.Add($l); return $l
}

# ---- 1. Bienvenue
$pWelcome = New-Page 'Bienvenue' "Cet assistant installe Proxmox VE dans une machine virtuelle Hyper-V, à partir de l'ISO officielle téléchargée sur proxmox.com."
$preBox = New-Object Windows.Forms.Label; $preBox.SetBounds(0, 90, 640, 130); $preBox.Font = New-Object Drawing.Font('Consolas', 9.5)
$pWelcome.Controls.Add($preBox)
$ok = { param($b) if ($b) { '[OK] ' } else { '[!!] ' } }
$preBox.Text = (& $ok $pre.EditionOk) + "Édition Windows : $($pre.Edition)`n" +
    (& $ok $pre.HyperV) + "Rôle Hyper-V" + $(if (-not $pre.HyperV) { ' : à activer (PowerShell admin : Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V-All, puis redémarrage)' } else { '' }) + "`n" +
    (& $ok $pre.Admin) + "Droits administrateur`n" +
    (& $ok $pre.Ssh) + "Client OpenSSH de Windows (post-installation)`n" +
    (& $ok $pre.Virtualization) + "Hyperviseur actif"
Add-Label $pWelcome "Type d'installation :" 240 0 300 | Out-Null
$rbAuto = New-Object Windows.Forms.RadioButton; $rbAuto.SetBounds(10, 268, 620, 24); $rbAuto.Font = $fontB
$rbAuto.Text = 'Automatique (recommandé)'; $rbAuto.Checked = ($S.Mode -eq 'auto'); $pWelcome.Controls.Add($rbAuto)
Add-Note $pWelcome "L'assistant pose les questions de l'installeur Proxmox, installe sans intervention puis configure Proxmox pour Hyper-V (intégration, réseau DHCP, dépôts)." 294 40 | ForEach-Object { $_.Left = 28; $_.Width = 600 }
$rbNative = New-Object Windows.Forms.RadioButton; $rbNative.SetBounds(10, 344, 620, 24); $rbNative.Font = $fontB
$rbNative.Text = 'Native : démarrer la VM sur l''ISO'; $rbNative.Checked = ($S.Mode -eq 'native'); $pWelcome.Controls.Add($rbNative)
Add-Note $pWelcome "La VM est créée et démarre sur l'ISO : l'installeur officiel de Proxmox s'ouvre dans la console Hyper-V et vous l'utilisez vous-même. Aucune configuration supplémentaire." 370 40 | ForEach-Object { $_.Left = 28; $_.Width = 600 }

# ---- 2. Licence
$pEula = New-Page 'Contrat de licence' 'Proxmox VE est un logiciel libre publié par Proxmox Server Solutions GmbH.'
$eula = New-Object Windows.Forms.TextBox; $eula.Multiline = $true; $eula.ReadOnly = $true; $eula.ScrollBars = 'Vertical'
$eula.SetBounds(0, 90, 640, 300); $eula.BackColor = [Drawing.Color]::WhiteSmoke
$eula.Text = "Proxmox VE est distribué sous licence GNU Affero General Public License v3 (AGPLv3).`r`n`r`n" +
    "Le contrat de licence utilisateur final (CLUF / EULA) complet est fourni dans l'ISO (fichier EULA) et affiché par l'installeur officiel. " +
    "Il est aussi consultable sur https://www.proxmox.com/en/about/legal`r`n`r`n" +
    "Points essentiels :`r`n" +
    " - le logiciel est fourni sans garantie ;`r`n" +
    " - le dépôt 'enterprise' et le support nécessitent un abonnement ; sans abonnement, cet assistant active le dépôt 'pve-no-subscription' (option modifiable) ;`r`n" +
    " - les marques Proxmox appartiennent a Proxmox Server Solutions GmbH.`r`n`r`n" +
    "Cet assistant n'est pas un produit Proxmox : il automatise l'installeur officiel, sans le modifier."
$pEula.Controls.Add($eula)
$cbEula = Add-Check $pEula "J'accepte le contrat de licence de Proxmox VE" 400 $S.EulaAccepted

# ---- 3. ISO
$pIso = New-Page 'Image ISO' "L'ISO officielle est téléchargée depuis enterprise.proxmox.com et vérifiée (SHA256)."
$rbDl = New-Object Windows.Forms.RadioButton; $rbDl.Text = 'Télécharger la version :'; $rbDl.SetBounds(0, 90, 190, 24); $rbDl.Checked = -not $S.IsoPath
$pIso.Controls.Add($rbDl)
$cbVer = New-Object Windows.Forms.ComboBox; $cbVer.DropDownStyle = 'DropDownList'; $cbVer.SetBounds(200, 90, 300, 24); $pIso.Controls.Add($cbVer)
[void]$cbVer.Items.Add('(dernière version)'); $cbVer.SelectedIndex = 0
$btnRefresh = New-Object Windows.Forms.Button; $btnRefresh.Text = 'Lister'; $btnRefresh.SetBounds(510, 89, 80, 26); $pIso.Controls.Add($btnRefresh)
$txtIsoDir = Add-Text $pIso 'Dossier de téléchargement :' 124 $S.IsoDir 300
$rbLocal = New-Object Windows.Forms.RadioButton; $rbLocal.Text = 'Utiliser une ISO locale :'; $rbLocal.SetBounds(0, 170, 190, 24); $rbLocal.Checked = [bool]$S.IsoPath
$pIso.Controls.Add($rbLocal)
$txtIso = New-Object Windows.Forms.TextBox; $txtIso.SetBounds(200, 170, 300, 24); $txtIso.Text = $S.IsoPath; $pIso.Controls.Add($txtIso)
$btnIso = New-Object Windows.Forms.Button; $btnIso.Text = 'Parcourir'; $btnIso.SetBounds(510, 169, 80, 26); $pIso.Controls.Add($btnIso)
$isoNote = Add-Note $pIso '' 215 60
$btnRefresh.Add_Click({
    try {
        $form.Cursor = 'WaitCursor'; $cbVer.Items.Clear(); [void]$cbVer.Items.Add('(dernière version)')
        foreach ($i in (Get-PveIsoList)) { [void]$cbVer.Items.Add($i.Version) }
        $cbVer.SelectedIndex = 0; $isoNote.Text = "$($cbVer.Items.Count - 1) versions disponibles."
    } catch { $isoNote.Text = "Liste indisponible : $($_.Exception.Message)" } finally { $form.Cursor = 'Default' }
})
$btnIso.Add_Click({
    $d = New-Object Windows.Forms.OpenFileDialog; $d.Filter = 'ISO Proxmox VE (*.iso)|*.iso'
    if ($d.ShowDialog() -eq 'OK') { $txtIso.Text = $d.FileName; $rbLocal.Checked = $true }
})

# ---- 4. Disque
$pDisk = New-Page 'Disque cible' "Disque virtuel (VHDX dynamique) de la VM : il n'occupe que l'espace réellement utilisé."
$cbFs = Add-Combo $pDisk 'Système de fichiers :' 95 @('ext4', 'xfs', 'zfs', 'btrfs') $S.Filesystem 150
$nDisk = Add-Num $pDisk 'Taille du disque :' 130 16 4096 $S.DiskGB 'Go'
$nSwap = Add-Num $pDisk 'Swap (ext4/xfs) :' 165 0 64 $S.SwapGB 'Go'
$diskNoteAuto = "ext4 / xfs : LVM avec volume 'local-lvm' (thin) pour les disques des invités. Prévoir 32 Go ou plus.`nzfs / btrfs : un seul disque (RAID0), compression et instantanés ; zfs consomme plus de mémoire."
$diskNoteNative = "Mode natif : seule la taille du disque de la VM est fixée ici. L'installeur Proxmox demandera lui-même le système de fichiers et le partitionnement. Prévoir 32 Go ou plus."
$diskNote = Add-Note $pDisk $diskNoteAuto 205 60
$diskFree = Add-Note $pDisk '' 275 30

# ---- 5. Localisation
$pLoc = New-Page 'Localisation et fuseau horaire' 'Comme dans l''installeur Proxmox.'
$cbCountry = Add-Combo $pLoc 'Pays (code ISO) :' 95 @('fr', 'be', 'ch', 'ca', 'lu', 'de', 'at', 'gb', 'us', 'es', 'it', 'nl', 'pt', 'br', 'jp') $S.Country 150 -Editable
$cbTz = Add-Combo $pLoc 'Fuseau horaire :' 130 (@($script:WinToIana.Values) + 'Europe/Brussels', 'Europe/Zurich', 'Europe/Luxembourg', 'America/Montreal' | Sort-Object -Unique) $S.Timezone 300 -Editable
$cbKbd = Add-Combo $pLoc 'Disposition du clavier :' 165 $script:PveKeyboards $S.Keyboard 150

# ---- 6. Mot de passe
$pPw = New-Page 'Administration' 'Compte root de Proxmox (connexion web : realm "Linux PAM").'
$txtPw1 = Add-Text $pPw 'Mot de passe root :' 95 $S.RootPassword 250 -Password
$txtPw2 = Add-Text $pPw 'Confirmation :' 130 $S.RootPassword 250 -Password
$txtMail = Add-Text $pPw 'E-mail administrateur :' 175 $S.Email 300
Add-Note $pPw "8 caractères minimum. Le mot de passe transite par un petit disque virtuel (fichier de réponses) supprimé a la fin de l'installation." 215 40 | Out-Null

# ---- 7. Reseau
$pNet = New-Page 'Configuration réseau' 'Interface de gestion de Proxmox (pont vmbr0 sur la carte de la VM).'
$txtFqdn = Add-Text $pNet 'Nom (FQDN) :' 95 $S.Fqdn 300
$rbDhcp = New-Object Windows.Forms.RadioButton; $rbDhcp.Text = 'DHCP (recommandé avec le "Default Switch" Hyper-V)'; $rbDhcp.SetBounds(0, 135, 620, 24)
$rbDhcp.Checked = ($S.NetMode -ne 'static'); $pNet.Controls.Add($rbDhcp)
$rbStatic = New-Object Windows.Forms.RadioButton; $rbStatic.Text = 'Adresse statique'; $rbStatic.SetBounds(0, 160, 620, 24)
$rbStatic.Checked = ($S.NetMode -eq 'static'); $pNet.Controls.Add($rbStatic)
$txtCidr = Add-Text $pNet 'Adresse IP / CIDR :' 195 $S.Cidr 200
$txtGw = Add-Text $pNet 'Passerelle :' 230 $S.Gateway 200
$txtDns = Add-Text $pNet 'Serveur DNS :' 265 $S.Dns 200
Add-Note $pNet "En DHCP, l'adresse peut changer quand Windows redémarre : utilisez le nom <hote>.mshome.net (DNS du Default Switch).`nUn second pont isolé en NAT (vmbr1, 10.111.0.0/24) est créé pour les invités." 305 60 | Out-Null
$toggleNet = { foreach ($c in @($txtCidr, $txtGw, $txtDns)) { $c.Enabled = $rbStatic.Checked } }
$rbStatic.Add_CheckedChanged($toggleNet); & $toggleNet

# ---- 8. VM Hyper-V
$pVm = New-Page 'Machine virtuelle Hyper-V' 'Génération 2, UEFI, Secure Boot (modèle Microsoft UEFI CA).'
$txtVm = Add-Text $pVm 'Nom de la VM :' 90 $S.VMName 200
$txtVmPath = Add-Text $pVm 'Dossier :' 125 $S.VMPath 300
$btnVmPath = New-Object Windows.Forms.Button; $btnVmPath.Text = 'Parcourir'; $btnVmPath.SetBounds(510, 124, 80, 26); $pVm.Controls.Add($btnVmPath)
$btnVmPath.Add_Click({ $d = New-Object Windows.Forms.FolderBrowserDialog; if ($d.ShowDialog() -eq 'OK') { $txtVmPath.Text = $d.SelectedPath } })
$nMem = Add-Num $pVm 'Mémoire :' 160 2 1024 $S.MemoryGB 'Go (statique)'
$nCpu = Add-Num $pVm 'Processeurs virtuels :' 195 1 ([Environment]::ProcessorCount) $S.Cpu ''
$cbSwitch = Add-Combo $pVm 'Commutateur virtuel :' 230 ($(if ($pre.Switches.Count) { $pre.Switches } else { @('Default Switch') })) $S.Switch 300
$cbSecure = Add-Check $pVm 'Secure Boot (Microsoft UEFI Certificate Authority)' 270 $S.SecureBoot
$cbNested = Add-Check $pVm 'Virtualisation imbriquée (VM KVM dans Proxmox)' 295 $S.Nested
$cbUpgrade = Add-Check $pVm 'Mettre à jour Proxmox après l''installation' 330 $S.Upgrade
$cbNoSub = Add-Check $pVm 'Activer le dépôt pve-no-subscription (sans abonnement)' 355 $S.NoSubscription
$vmFree = Add-Note $pVm '' 390 40

# ---- 9. Resume
$pSum = New-Page 'Résumé' 'Vérifiez les paramètres avant de lancer l''installation.'
$sumBox = New-Object Windows.Forms.TextBox; $sumBox.Multiline = $true; $sumBox.ReadOnly = $true; $sumBox.ScrollBars = 'Vertical'
$sumBox.Font = New-Object Drawing.Font('Consolas', 9.5); $sumBox.SetBounds(0, 90, 640, 340); $pSum.Controls.Add($sumBox)

# ---- 10. Installation
$pRun = New-Page 'Installation' ''
$status = New-Object Windows.Forms.Label; $status.SetBounds(0, 45, 640, 22); $status.Font = $fontB; $pRun.Controls.Add($status)
$bar = New-Object Windows.Forms.ProgressBar; $bar.SetBounds(0, 72, 640, 22); $pRun.Controls.Add($bar)
$logBox = New-Object Windows.Forms.TextBox; $logBox.Multiline = $true; $logBox.ReadOnly = $true; $logBox.ScrollBars = 'Vertical'
$logBox.Font = New-Object Drawing.Font('Consolas', 8.5); $logBox.SetBounds(0, 105, 640, 335); $pRun.Controls.Add($logBox)
$btnOpen = New-Object Windows.Forms.Button; $btnOpen.Text = 'Ouvrir l''interface web'; $btnOpen.SetBounds(0, 450, 180, 30); $btnOpen.Visible = $false
$btnConsole = New-Object Windows.Forms.Button; $btnConsole.Text = 'Console de la VM'; $btnConsole.SetBounds(190, 450, 150, 30)
$pRun.Controls.AddRange(@($btnOpen, $btnConsole))
$btnConsole.Add_Click({ Start-Process vmconnect.exe -ArgumentList 'localhost', $S.VMName })

# ------------------------------------------------------------------ navigation
$allPages = @(
    @{ P = $pWelcome; N = 'Bienvenue'; M = 'both' }, @{ P = $pEula; N = 'Licence'; M = 'auto' },
    @{ P = $pIso; N = 'Image ISO'; M = 'both' }, @{ P = $pDisk; N = 'Disque cible'; M = 'both' },
    @{ P = $pLoc; N = 'Localisation'; M = 'auto' }, @{ P = $pPw; N = 'Administration'; M = 'auto' },
    @{ P = $pNet; N = 'Réseau'; M = 'auto' }, @{ P = $pVm; N = 'Machine virtuelle'; M = 'both' },
    @{ P = $pSum; N = 'Résumé'; M = 'both' }, @{ P = $pRun; N = 'Installation'; M = 'both' })
$stepLabels = @()
for ($i = 0; $i -lt $allPages.Count; $i++) {
    $l = New-Object Windows.Forms.Label; $l.Text = $allPages[$i].N; $l.ForeColor = [Drawing.Color]::Silver
    $l.SetBounds(22, 100 + $i * 30, 180, 24); $side.Controls.Add($l); $stepLabels += $l
}
$script:cur = 0
function Get-Visible { $m = if ($rbNative.Checked) { 'native' } else { 'auto' }; return @(0..($allPages.Count - 1) | Where-Object { $allPages[$_].M -eq 'both' -or $allPages[$_].M -eq $m }) }

function Save-Settings {
    $S.Mode = if ($rbNative.Checked) { 'native' } else { 'auto' }
    $S.EulaAccepted = $cbEula.Checked
    $S.IsoPath = if ($rbLocal.Checked) { $txtIso.Text.Trim() } else { '' }
    $S.IsoVersion = if ($cbVer.SelectedIndex -gt 0) { [string]$cbVer.SelectedItem } else { '' }
    $S.IsoDir = $txtIsoDir.Text.Trim()
    $S.Filesystem = [string]$cbFs.SelectedItem; $S.DiskGB = [int]$nDisk.Value; $S.SwapGB = [int]$nSwap.Value
    $S.Country = $cbCountry.Text.Trim().ToLower(); $S.Timezone = $cbTz.Text.Trim(); $S.Keyboard = [string]$cbKbd.SelectedItem
    $S.RootPassword = $txtPw1.Text; $S.Email = $txtMail.Text.Trim()
    $S.Fqdn = $txtFqdn.Text.Trim(); $S.NetMode = if ($rbStatic.Checked) { 'static' } else { 'dhcp' }
    $S.Cidr = $txtCidr.Text.Trim(); $S.Gateway = $txtGw.Text.Trim(); $S.Dns = $txtDns.Text.Trim()
    $S.VMName = $txtVm.Text.Trim(); $S.VMPath = $txtVmPath.Text.Trim()
    $S.MemoryGB = [int]$nMem.Value; $S.Cpu = [int]$nCpu.Value; $S.Switch = [string]$cbSwitch.SelectedItem
    $S.SecureBoot = $cbSecure.Checked; $S.Nested = $cbNested.Checked; $S.Upgrade = $cbUpgrade.Checked; $S.NoSubscription = $cbNoSub.Checked
}

function Test-Page([int]$idx) {
    Save-Settings
    $p = $allPages[$idx].P
    $msg = $null
    if ($p -eq $pWelcome -and -not $pre.Ready -and -not $Render) { $msg = 'Prérequis non remplis : voir la liste ci-dessus.' }
    elseif ($p -eq $pEula -and -not $S.EulaAccepted) { $msg = 'Vous devez accepter le contrat de licence.' }
    elseif ($p -eq $pIso -and $S.IsoPath -and -not (Test-Path $S.IsoPath)) { $msg = 'Fichier ISO introuvable.' }
    elseif ($p -eq $pPw) {
        if ($txtPw1.Text -ne $txtPw2.Text) { $msg = 'Les mots de passe ne correspondent pas.' }
        elseif ($txtPw1.Text.Length -lt 8) { $msg = 'Mot de passe : 8 caractères minimum.' }
    } elseif ($p -eq $pDisk -and $S.DiskGB -lt 32 -and ($S.Mode -eq 'native' -or $S.Filesystem -in 'ext4', 'xfs')) {
        $q = "Avec $($S.DiskGB) Go, il ne restera pas de place pour le stockage 'local-lvm' des invités (32 Go ou plus conseillés).`n`nContinuer quand même ?"
        if ([Windows.Forms.MessageBox]::Show($q, 'Proxmox VE', 'YesNo', 'Warning') -ne 'Yes') { return $false }
    } elseif ($p -eq $pSum) {
        $e = Test-PveSettings $S; if ($e.Count) { $msg = $e -join "`n" }
    }
    if ($msg) { [void][Windows.Forms.MessageBox]::Show($msg, 'Proxmox VE', 'OK', 'Warning'); return $false }
    return $true
}

function Update-Summary {
    $free = Get-PveFreeGB $S.VMPath
    $lines = @("Mode              : $(if ($S.Mode -eq 'native') {'natif (installeur officiel dans la console)'} else {'automatique'})",
        "ISO               : $(if ($S.IsoPath) {$S.IsoPath} elseif ($S.IsoVersion) {"proxmox-ve_$($S.IsoVersion).iso (téléchargement)"} else {'dernière version (téléchargement)'})")
    if ($S.Mode -eq 'auto') {
        $lines += @("Système de fichiers: $($S.Filesystem), disque $($S.DiskGB) Go$(if ($S.Filesystem -in 'ext4','xfs') {", swap $($S.SwapGB) Go"})",
            "Pays / fuseau     : $($S.Country) / $($S.Timezone)", "Clavier           : $($S.Keyboard)",
            "E-mail            : $($S.Email)", "Nom               : $($S.Fqdn)",
            "Réseau            : $(if ($S.NetMode -eq 'static') {"$($S.Cidr) gw $($S.Gateway) dns $($S.Dns)"} else {'DHCP'})",
            "Après installation: $(if ($S.Upgrade) {'mise à jour, '})$(if ($S.NoSubscription) {'dépôt no-subscription, '})intégration Hyper-V")
    } else {
        $lines += "Disque            : $($S.DiskGB) Go (partitionnement choisi dans l'installeur Proxmox)"
    }
    $lines += @('', "VM Hyper-V        : $($S.VMName) - $($S.Cpu) vCPU, $($S.MemoryGB) Go, $($S.DiskGB) Go",
        "Dossier           : $(Join-Path $S.VMPath $S.VMName) ($free Go libres)",
        "Commutateur       : $($S.Switch)",
        "Options           : Secure Boot $(if ($S.SecureBoot) {'oui'} else {'non'}), imbrication $(if ($S.Nested) {'oui'} else {'non'})")
    $sumBox.Text = $lines -join "`r`n"
}

function Show-Page([int]$idx) {
    foreach ($a in $allPages) { $a.P.Visible = $false }
    $allPages[$idx].P.Visible = $true; $script:cur = $idx
    $vis = Get-Visible
    for ($i = 0; $i -lt $stepLabels.Count; $i++) {
        $stepLabels[$i].Visible = $vis -contains $i
        $stepLabels[$i].ForeColor = if ($i -eq $idx) { $orange } elseif ($i -lt $idx) { [Drawing.Color]::White } else { [Drawing.Color]::Gray }
        $stepLabels[$i].Font = if ($i -eq $idx) { $fontB } else { $fontN }
    }
    $y = 100; foreach ($i in $vis) { $stepLabels[$i].Top = $y; $y += 30 }
    $btnBack.Enabled = $idx -gt 0 -and $allPages[$idx].P -ne $pRun
    $btnNext.Text = if ($allPages[$idx].P -eq $pSum) { 'Installer' } else { 'Suivant >' }
    $btnNext.Visible = $allPages[$idx].P -ne $pRun
    if ($allPages[$idx].P -eq $pSum) { Save-Settings; Update-Summary }
    $native = $rbNative.Checked
    foreach ($c in @($cbFs, $nSwap)) { $c.Enabled = -not $native }
    $diskNote.Text = if ($native) { $diskNoteNative } else { $diskNoteAuto }
    foreach ($c in @($cbUpgrade, $cbNoSub)) { $c.Visible = -not $native }
    if ($allPages[$idx].P -eq $pDisk) { $diskFree.Text = "Espace libre sur le disque de la VM ($($S.VMPath)) : $(Get-PveFreeGB $S.VMPath) Go." }
    if ($allPages[$idx].P -eq $pVm) { $vmFree.Text = "Espace libre : $(Get-PveFreeGB $txtVmPath.Text) Go. Prévoir au moins 10 Go plus l'ISO (~1,7 Go)." }
}

$btnNext.Add_Click({
    if (-not (Test-Page $script:cur)) { return }
    $vis = Get-Visible
    $pos = [array]::IndexOf($vis, $script:cur)
    if ($allPages[$script:cur].P -eq $pSum) { Start-Install; return }
    Show-Page $vis[$pos + 1]
})
$btnBack.Add_Click({ $vis = Get-Visible; $pos = [array]::IndexOf($vis, $script:cur); if ($pos -gt 0) { Show-Page $vis[$pos - 1] } })

# ------------------------------------------------------------------ background install
$state = [hashtable]::Synchronized(@{ Percent = 0; SubPercent = 0; Status = ''; Done = $false; Error = $null; Url = $null; Cancel = $false; Prompt = $null; Password = $null; Skip = $false })
$queue = New-Object Collections.Concurrent.ConcurrentQueue[string]
$script:ps = $null

function Start-Install {
    $btnCancel.Text = 'Arrêter'
    Show-Page ([array]::IndexOf(@($allPages | ForEach-Object { $_.P }), $pRun))
    $rs = [RunspaceFactory]::CreateRunspace(); $rs.ApartmentState = 'STA'; $rs.Open()
    $script:ps = [PowerShell]::Create(); $script:ps.Runspace = $rs
    [void]$script:ps.AddScript({
        param($Here, $Settings, $State, $Queue, $LogFile)
        $ErrorActionPreference = 'Stop'
        . (Join-Path $Here 'lib\Engine.ps1')
        $script:PveState = $State; $script:PveLogQueue = $Queue; $script:PveLogFile = $LogFile
        try {
            Import-Module Hyper-V -ErrorAction SilentlyContinue
            if ($Settings.Mode -eq 'native') { Install-PveNative $Settings $Here } else { Install-PveAuto $Settings $Here | Out-Null }
        } catch {
            $State.Error = $_.Exception.Message
            Write-PveLog $_.Exception.Message 'ERROR'
            Write-PveLog ($_.ScriptStackTrace) 'ERROR'
        } finally { $State.Done = $true }
    }).AddArgument($Here).AddArgument($S).AddArgument($state).AddArgument($queue).AddArgument($script:PveLogFile)
    $script:handle = $script:ps.BeginInvoke()
    $timer.Start()
}

$timer = New-Object Windows.Forms.Timer; $timer.Interval = 500
$script:prompting = $false
$timer.Add_Tick({
    # Root password requested by the background install (native mode): modal dialog.
    if ($state.Prompt -and -not $script:prompting) {
        $script:prompting = $true
        try {
            $pw = Show-PvePasswordDialog $state.Prompt
            if ($pw) { $state.Password = $pw } else { $state.Skip = $true }
        } finally { $state.Prompt = $null; $script:prompting = $false }
    }
    $line = $null
    while ($queue.TryDequeue([ref]$line)) { $logBox.AppendText($line + "`r`n") }
    $bar.Value = [math]::Min(100, [math]::Max(0, [int]$state.Percent))
    $status.Text = $state.Status
    if ($state.Done) {
        $timer.Stop(); $btnCancel.Text = 'Fermer'
        if ($state.Error) {
            $status.ForeColor = [Drawing.Color]::Firebrick; $status.Text = "Échec : $($state.Error)"
            $logBox.AppendText("`r`nJournal complet : $($script:PveLogFile)`r`n")
        } else {
            $status.ForeColor = [Drawing.Color]::ForestGreen
            if ($state.Url) { $status.Text = "Proxmox VE est prêt : $($state.Url)"; $btnOpen.Visible = $true }
        }
    }
})
$btnOpen.Add_Click({ if ($state.Url) { Start-Process $state.Url } })
$btnCancel.Add_Click({
    if ($script:ps -and -not $state.Done) {
        if ([Windows.Forms.MessageBox]::Show('Arrêter l''installation ? La VM restera dans son etat actuel.', 'Proxmox VE', 'YesNo', 'Question') -eq 'Yes') { $state.Cancel = $true }
        return
    }
    $form.Close()
})

# ------------------------------------------------------------------ render (tests) / run
if ($Render) {
    New-Item -ItemType Directory -Force -Path $Render | Out-Null
    $form.Show(); if ($S.Mode -eq 'native') { $rbNative.Checked = $true } else { $rbAuto.Checked = $true }
    for ($i = 0; $i -lt $allPages.Count; $i++) {
        if ($allPages[$i].P -eq $pSum) { $txtPw1.Text = 'xxxxxxxx'; $txtPw2.Text = 'xxxxxxxx' }
        Show-Page $i; [Windows.Forms.Application]::DoEvents()
        if ($allPages[$i].P -eq $pRun) {
            $status.Text = 'Installation automatique de Proxmox VE (10 à 20 min)'; $bar.Value = 35
            $logBox.Text = "12:00:01 [INFO] == ISO Proxmox VE officielle`r`n12:00:02 [INFO] ISO déjà presente, vérification`r`n12:01:10 [INFO] == Création de la VM Hyper-V`r`n12:01:40 [INFO] Menu : Advanced Options > Install Proxmox VE (Automated)`r`n12:03:12 [INFO] Installation en cours (le disque se remplit)."
        }
        $bmp = New-Object Drawing.Bitmap($form.Width, $form.Height)
        $form.DrawToBitmap($bmp, (New-Object Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
        $png = '{0:00}-{1}.png' -f $i, ($allPages[$i].N -replace '[^A-Za-z0-9-]', '')
        $bmp.Save((Join-Path $Render $png), [Drawing.Imaging.ImageFormat]::Png)
    }
    $form.Close(); exit 0
}

Show-Page 0
[void]$form.ShowDialog()

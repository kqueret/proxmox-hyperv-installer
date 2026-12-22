# Builds a small fixed VHD holding an MBR + one FAT16 partition with the given
# files (long file names supported). Pure .NET: no admin rights, no mounting,
# no Hyper-V module. Used to hand answer.toml to the Proxmox auto-installer
# ("proxmox-fetch-answer partition proxmox-ais").
#
#   New-AnswerVhd -Path C:\x\answer.vhd -Label 'PROXMOX-AIS' -Files @{ 'answer.toml' = $bytes }
#
# PowerShell 5.1 compatible, ASCII only.

Set-StrictMode -Version 2

function Set-LE16([byte[]]$b, [int]$o, [int]$v) { $b[$o] = $v -band 0xFF; $b[$o + 1] = ($v -shr 8) -band 0xFF }
function Set-LE32([byte[]]$b, [int]$o, [long]$v) { for ($i = 0; $i -lt 4; $i++) { $b[$o + $i] = ($v -shr (8 * $i)) -band 0xFF } }
function Set-BE32([byte[]]$b, [int]$o, [long]$v) { for ($i = 0; $i -lt 4; $i++) { $b[$o + $i] = ($v -shr (8 * (3 - $i))) -band 0xFF } }
function Set-BE64([byte[]]$b, [int]$o, [UInt64]$v) { for ($i = 0; $i -lt 8; $i++) { $b[$o + $i] = [byte](($v -shr (8 * (7 - $i))) -band 0xFF) } }
function Set-Ascii([byte[]]$b, [int]$o, [string]$s) { $a = [Text.Encoding]::ASCII.GetBytes($s); [Array]::Copy($a, 0, $b, $o, $a.Length) }

function Get-ShortName([string]$name, [int]$n) {
    # 8.3 alias "BASE~N.EXT" (uppercase, invalid chars dropped), 11 bytes padded.
    $base = [IO.Path]::GetFileNameWithoutExtension($name).ToUpper() -replace '[^A-Z0-9_]', ''
    $ext = [IO.Path]::GetExtension($name).TrimStart('.').ToUpper() -replace '[^A-Z0-9_]', ''
    $tail = "~$n"
    if ($base.Length -gt (8 - $tail.Length)) { $base = $base.Substring(0, 8 - $tail.Length) }
    if ($ext.Length -gt 3) { $ext = $ext.Substring(0, 3) }
    return ($base + $tail).PadRight(8) + $ext.PadRight(3)
}

function Get-LfnChecksum([byte[]]$short11) {
    $sum = 0
    foreach ($c in $short11) { $sum = ((($sum -band 1) -shl 7) + ($sum -shr 1) + $c) -band 0xFF }
    return $sum
}

function New-DirEntries([string]$name, [int]$index, [int]$cluster, [int]$size) {
    # LFN entries (reverse order) followed by the 8.3 entry.
    $short = [Text.Encoding]::ASCII.GetBytes((Get-ShortName $name $index))
    $ck = Get-LfnChecksum $short
    $chars = $name.ToCharArray()
    $count = [math]::Ceiling(($chars.Length + 1) / 13)
    $entries = New-Object System.Collections.Generic.List[byte[]]
    for ($seq = $count; $seq -ge 1; $seq--) {
        $e = New-Object byte[] 32
        $e[0] = $seq; if ($seq -eq $count) { $e[0] = $seq -bor 0x40 }
        $e[11] = 0x0F; $e[13] = $ck
        $offs = @(1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30)
        for ($k = 0; $k -lt 13; $k++) {
            $pos = ($seq - 1) * 13 + $k
            if ($pos -lt $chars.Length) { $v = [int]$chars[$pos] }
            elseif ($pos -eq $chars.Length) { $v = 0 }
            else { $v = 0xFFFF }
            Set-LE16 $e $offs[$k] $v
        }
        $entries.Add($e)
    }
    $d = New-Object byte[] 32
    [Array]::Copy($short, 0, $d, 0, 11)
    $d[11] = 0x20                                  # archive
    Set-LE16 $d 26 $cluster
    Set-LE32 $d 28 $size
    # date 2026-01-01 00:00 (fixed, reproducible)
    Set-LE16 $d 16 ((46 -shl 9) -bor (1 -shl 5) -bor 1); Set-LE16 $d 24 ((46 -shl 9) -bor (1 -shl 5) -bor 1)
    $entries.Add($d)
    return , $entries
}

function New-AnswerVhd {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][hashtable]$Files,      # name -> byte[]
        [string]$Label = 'PROXMOX-AIS',
        [int]$SizeMB = 16
    )
    $sec = 512
    $totalSectors = $SizeMB * 2048
    $partStart = 2048
    $partSectors = $totalSectors - $partStart
    $spc = 4; $reserved = 4; $nFats = 2; $rootEntries = 512; $fatSectors = 32
    $rootSectors = $rootEntries * 32 / $sec
    $dataStart = $reserved + $nFats * $fatSectors + $rootSectors
    $clusterBytes = $spc * $sec

    $disk = New-Object byte[] ($totalSectors * $sec)

    # --- MBR
    Set-LE32 $disk 440 0x50564548                  # disk signature
    $p = 446
    $disk[$p] = 0x00; $disk[$p + 4] = 0x06          # FAT16 (>32MB CHS-less is fine for Linux)
    $disk[$p + 1] = 0xFE; $disk[$p + 2] = 0xFF; $disk[$p + 3] = 0xFF
    $disk[$p + 5] = 0xFE; $disk[$p + 6] = 0xFF; $disk[$p + 7] = 0xFF
    Set-LE32 $disk ($p + 8) $partStart
    Set-LE32 $disk ($p + 12) $partSectors
    $disk[510] = 0x55; $disk[511] = 0xAA

    # --- FAT16 boot sector
    $b = $partStart * $sec
    $disk[$b] = 0xEB; $disk[$b + 1] = 0x3C; $disk[$b + 2] = 0x90
    Set-Ascii $disk ($b + 3) 'MSWIN4.1'
    Set-LE16 $disk ($b + 11) $sec
    $disk[$b + 13] = $spc
    Set-LE16 $disk ($b + 14) $reserved
    $disk[$b + 16] = $nFats
    Set-LE16 $disk ($b + 17) $rootEntries
    if ($partSectors -lt 65536) { Set-LE16 $disk ($b + 19) $partSectors } else { Set-LE32 $disk ($b + 32) $partSectors }
    $disk[$b + 21] = 0xF8
    Set-LE16 $disk ($b + 22) $fatSectors
    Set-LE16 $disk ($b + 24) 63
    Set-LE16 $disk ($b + 26) 255
    Set-LE32 $disk ($b + 28) $partStart
    $disk[$b + 36] = 0x80; $disk[$b + 38] = 0x29
    Set-LE32 $disk ($b + 39) 0x20261222
    Set-Ascii $disk ($b + 43) ($Label.ToUpper().PadRight(11).Substring(0, 11))
    Set-Ascii $disk ($b + 54) 'FAT16   '
    $disk[$b + 510] = 0x55; $disk[$b + 511] = 0xAA

    # --- files: root directory + FAT chains + data
    $fat = New-Object byte[] ($fatSectors * $sec)
    Set-LE16 $fat 0 0xFFF8; Set-LE16 $fat 2 0xFFFF
    $root = New-Object byte[] ($rootSectors * $sec)
    $ro = 0
    $vol = New-Object byte[] 32
    Set-Ascii $vol 0 ($Label.ToUpper().PadRight(11).Substring(0, 11)); $vol[11] = 0x08
    [Array]::Copy($vol, 0, $root, $ro, 32); $ro += 32

    $nextCluster = 2; $idx = 1
    foreach ($name in ($Files.Keys | Sort-Object)) {
        [byte[]]$content = $Files[$name]
        $nClusters = [math]::Max(1, [math]::Ceiling($content.Length / $clusterBytes))
        $first = $nextCluster
        if ($content.Length -eq 0) { $first = 0; $nClusters = 0 }
        for ($c = 0; $c -lt $nClusters; $c++) {
            $cl = $first + $c
            $val = 0xFFFF; if ($c -lt $nClusters - 1) { $val = $cl + 1 }
            Set-LE16 $fat ($cl * 2) $val
        }
        if ($content.Length -gt 0) {
            $off = ($partStart + $dataStart + ($first - 2) * $spc) * $sec
            [Array]::Copy($content, 0, $disk, $off, $content.Length)
        }
        foreach ($e in (New-DirEntries $name $idx $first $content.Length)) {
            [Array]::Copy($e, 0, $root, $ro, 32); $ro += 32
        }
        $nextCluster += $nClusters; $idx++
    }
    for ($f = 0; $f -lt $nFats; $f++) {
        [Array]::Copy($fat, 0, $disk, ($partStart + $reserved + $f * $fatSectors) * $sec, $fat.Length)
    }
    [Array]::Copy($root, 0, $disk, ($partStart + $reserved + $nFats * $fatSectors) * $sec, $root.Length)

    # --- VHD footer (fixed disk), big-endian
    $ft = New-Object byte[] 512
    Set-Ascii $ft 0 'conectix'
    Set-BE32 $ft 8 2
    Set-BE32 $ft 12 0x00010000
    Set-BE64 $ft 16 ([UInt64]::MaxValue)
    Set-BE32 $ft 24 ([long]((Get-Date).ToUniversalTime() - [datetime]'2000-01-01').TotalSeconds)
    Set-Ascii $ft 28 'pvhv'
    Set-BE32 $ft 32 0x00010000
    Set-Ascii $ft 36 'Wi2k'
    Set-BE64 $ft 40 ([UInt64]$disk.Length)
    Set-BE64 $ft 48 ([UInt64]$disk.Length)
    # CHS geometry (VHD spec algorithm)
    $ts = [long]$totalSectors
    if ($ts -gt 65535 * 16 * 255) { $ts = 65535 * 16 * 255 }
    if ($ts -ge 65535 * 16 * 63) { $spt = 255; $hds = 16; $cth = [math]::Floor($ts / $spt) }
    else {
        $spt = 17; $cth = [math]::Floor($ts / $spt)
        $hds = [math]::Floor(($cth + 1023) / 1024); if ($hds -lt 4) { $hds = 4 }
        if ($cth -ge $hds * 1024 -or $hds -gt 16) { $spt = 31; $hds = 16; $cth = [math]::Floor($ts / $spt) }
        if ($cth -ge $hds * 1024) { $spt = 63; $hds = 16; $cth = [math]::Floor($ts / $spt) }
    }
    $cyl = [math]::Floor($cth / $hds)
    $ft[56] = ($cyl -shr 8) -band 0xFF; $ft[57] = $cyl -band 0xFF; $ft[58] = $hds; $ft[59] = $spt
    Set-BE32 $ft 60 2                               # fixed
    $g = [guid]::NewGuid().ToByteArray(); [Array]::Copy($g, 0, $ft, 68, 16)
    $sum = 0; foreach ($x in $ft) { $sum += $x }
    Set-BE32 $ft 64 ((-bnot $sum) -band 0xFFFFFFFFL)

    $fs = [IO.File]::Create($Path)
    try { $fs.Write($disk, 0, $disk.Length); $fs.Write($ft, 0, 512) } finally { $fs.Close() }
}

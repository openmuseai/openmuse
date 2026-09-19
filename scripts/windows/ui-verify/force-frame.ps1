# Force a new composited desktop frame for DXGI Desktop Duplication.
#
# Desktop Duplication only yields a frame after the composed desktop changed;
# a still screen (and cursor-only movement, which is not part of the duplicated
# image) yields nothing. Flashing a tiny topmost window in the far corner makes
# the desktop dirty without covering the application.
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = 'None'
$form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point(2, 2)
$form.Size = New-Object System.Drawing.Size(6, 6)
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.BackColor = [System.Drawing.Color]::Magenta
$form.Show()
[System.Windows.Forms.Application]::DoEvents()
Start-Sleep -Milliseconds 350
$form.Close()
$form.Dispose()
Write-Output "frame nudge flashed"

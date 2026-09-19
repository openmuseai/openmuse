# UI Automation access to the running OpenMuse window.
#
# Flutter publishes its widget semantics to UIA, so the accessibility tree is a
# faithful, pixel-independent view of what is on screen -- and elements can be
# invoked directly, which avoids guessing screen coordinates. Output is written
# to a UTF-8 file because the console code page mangles non-ASCII labels.
param(
    [ValidateSet('dump', 'invoke', 'click', 'list')]
    [string]$Mode = 'dump',
    [string]$Name = '',
    [string]$Out = (Join-Path (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))) 'tmp\ui-verify') + '\uia-tree.txt',
    [int]$Limit = 400
)

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$True = [System.Windows.Automation.Condition]::TrueCondition

$proc = Get-Process -Name OpenMuse -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) { Write-Output 'OpenMuse not running'; exit 1 }

$root = $AE::RootElement
$cond = New-Object System.Windows.Automation.PropertyCondition($AE::ProcessIdProperty, $proc.Id)
$windows = $root.FindAll($TS::Children, $cond)

$main = $null
for ($i = 0; $i -lt $windows.Count; $i++) {
    $w = $windows.Item($i)
    if ($w.Current.ClassName -eq 'FLUTTER_RUNNER_WIN32_WINDOW') { $main = $w; break }
}
if (-not $main) {
    for ($i = 0; $i -lt $windows.Count; $i++) {
        $w = $windows.Item($i)
        if ($w.Current.BoundingRectangle.Width -gt 600) { $main = $w; break }
    }
}
if (-not $main) { Write-Output "no OpenMuse window found ($($windows.Count) top-level)"; exit 1 }

# Flutter only builds its semantics tree once an accessibility client asks for
# it (the FromHandle above sends WM_GETOBJECT); the tree appears a frame or two
# later, so poll until it shows up.
$all = $null
for ($attempt = 0; $attempt -lt 12; $attempt++) {
    $all = $main.FindAll($TS::Descendants, $True)
    if ($all.Count -gt 0) { break }
    Start-Sleep -Milliseconds 500
    $main = $AE::FromHandle([IntPtr]$main.Current.NativeWindowHandle)
}
Write-Output "window='$($main.Current.Name)' elements=$($all.Count)"

function Describe([int]$i) {
    $n = $all.Item($i)
    $r = $n.Current.BoundingRectangle
    return [pscustomobject]@{
        index = $i
        type = $n.Current.ControlType.ProgrammaticName
        name = $n.Current.Name
        class = $n.Current.ClassName
        left = [int]$r.Left
        top = [int]$r.Top
        width = [int]$r.Width
        height = [int]$r.Height
        offscreen = $n.Current.IsOffscreen
    }
}

switch ($Mode) {
    'dump' {
        $lines = New-Object System.Collections.ArrayList
        $null = $lines.Add("window='$($main.Current.Name)' elements=$($all.Count)")
        $shown = 0
        for ($i = 0; $i -lt $all.Count -and $shown -lt $Limit; $i++) {
            $d = Describe $i
            if ([string]::IsNullOrWhiteSpace($d.name)) { continue }
            $shown++
            $null = $lines.Add(("[{0}] type={1} name='{2}' rect={3},{4} {5}x{6} offscreen={7}" -f `
                $d.index, $d.type, $d.name, $d.left, $d.top, $d.width, $d.height, $d.offscreen))
        }
        $null = $lines.Add("shown=$shown")
        Set-Content -Path $Out -Value $lines -Encoding utf8
        Write-Output "wrote $Out ($shown named elements)"
    }
    'list' {
        for ($i = 0; $i -lt $all.Count -and $i -lt $Limit; $i++) {
            $d = Describe $i
            if ([string]::IsNullOrWhiteSpace($d.name)) { continue }
            if ($d.name -like $Name) { Write-Output ("[{0}] {1} rect={2},{3} {4}x{5}" -f $d.index, $d.name, $d.left, $d.top, $d.width, $d.height) }
        }
    }
    default {
        $target = -1
        for ($i = 0; $i -lt $all.Count; $i++) {
            $n = $all.Item($i)
            if ($n.Current.Name -eq $Name) { $target = $i; break }
        }
        if ($target -lt 0) { Write-Output "element '$Name' not found"; exit 2 }
        $node = $all.Item($target)
        $d = Describe $target
        Write-Output ("target [{0}] type={1} rect={2},{3} {4}x{5}" -f $d.index, $d.type, $d.left, $d.top, $d.width, $d.height)

        if ($Mode -eq 'invoke') {
            $patterns = @(
                [System.Windows.Automation.InvokePattern]::Pattern,
                [System.Windows.Automation.SelectionItemPattern]::Pattern,
                [System.Windows.Automation.ExpandCollapsePattern]::Pattern
            )
            foreach ($pattern in $patterns) {
                try {
                    $p = $node.GetCurrentPattern($pattern)
                    if ($pattern -eq [System.Windows.Automation.InvokePattern]::Pattern) { $p.Invoke() }
                    elseif ($pattern -eq [System.Windows.Automation.SelectionItemPattern]::Pattern) { $p.Select() }
                    else { $p.Expand() }
                    Write-Output "invoked pattern $($pattern.ProgrammaticName)"
                    exit 0
                } catch {
                    Write-Output "pattern $($pattern.ProgrammaticName) failed: $($_.Exception.Message)"
                }
            }
            Write-Output 'no invokable pattern; use click'
            exit 3
        }

        if ($Mode -eq 'click') {
            Add-Type @'
using System;
using System.Runtime.InteropServices;
public class Mouse5 {
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
}
'@
            $x = $d.left + [int]($d.width / 2)
            $y = $d.top + [int]($d.height / 2)
            [void][Mouse5]::SetCursorPos($x, $y)
            Start-Sleep -Milliseconds 150
            [Mouse5]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)   # LEFTDOWN
            Start-Sleep -Milliseconds 60
            [Mouse5]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)   # LEFTUP
            Write-Output "clicked at $x,$y"
        }
    }
}

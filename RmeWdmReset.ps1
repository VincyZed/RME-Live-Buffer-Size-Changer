[CmdletBinding()]
param(
    [ValidateSet('Configure', 'Probe', 'Reset', 'Ui', 'SetRate')]
    [string]$Action = 'Configure',
    [int]$Rate = 0,
    [int]$BufferSize = 0,
    [int]$DelayMs = 0,
    [switch]$KeepOpen,
    [switch]$NoLaunch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ('RmeWdmReset.Native' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

namespace RmeWdmReset
{
    [StructLayout(LayoutKind.Sequential)]
    public struct WindowRect
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    public static class Native
    {
        [DllImport("user32.dll")]
        public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, StringBuilder lParam);

        [DllImport("user32.dll")]
        public static extern bool IsWindowEnabled(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern IntPtr GetParent(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern int GetDlgCtrlID(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern IntPtr GetDlgItem(IntPtr hDlg, int nIDDlgItem);

        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern int GetWindowLong(IntPtr hWnd, int nIndex);

        [DllImport("user32.dll")]
        public static extern bool GetWindowRect(IntPtr hWnd, out WindowRect rect);

        [DllImport("user32.dll")]
        public static extern bool SetCursorPos(int X, int Y);

        [DllImport("user32.dll")]
        public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint dwData, UIntPtr dwExtraInfo);

        [DllImport("kernel32.dll")]
        public static extern IntPtr GetConsoleWindow();
    }
}
'@
}

$SettingsTitle = 'Fireface USB Settings'
$SettingsExe = 'C:\Program Files\RME\Fireface\firefaceusb_x64.exe'

$CB_GETCOUNT    = [uint32]0x0146
$CB_GETCURSEL   = [uint32]0x0147
$CB_GETLBTEXT   = [uint32]0x0148
$CB_SETCURSEL   = [uint32]0x014E
$WM_COMMAND     = [uint32]0x0111
$WM_CLOSE       = [uint32]0x0010
$BM_CLICK       = [uint32]0x00F5
$CBN_SELCHANGE  = 1

function Find-SettingsWindow {
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    $windows = $root.FindAll(
        [System.Windows.Automation.TreeScope]::Children,
        [System.Windows.Automation.Condition]::TrueCondition
    )

    foreach ($window in $windows) {
        try {
            if ($window.Current.Name -eq $SettingsTitle -and
                $window.Current.ClassName -eq '#32770') {
                return $window
            }
        } catch {
            # A window can disappear while we enumerate; ignore it.
        }
    }
    return $null
}

function Ensure-SettingsWindow {
    param([switch]$NoLaunch)

    $window = Find-SettingsWindow
    if ($null -ne $window) {
        return [pscustomobject]@{ Window = $window; OpenedByScript = $false }
    }

    if ($NoLaunch) {
        throw "$SettingsTitle is not open. Open the RME control panel first."
    }
    if (-not (Test-Path -LiteralPath $SettingsExe)) {
        throw "RME control panel not found: $SettingsExe"
    }

    Start-Process -FilePath $SettingsExe
    for ($i = 0; $i -lt 120; $i++) {
        Start-Sleep -Milliseconds 50
        $window = Find-SettingsWindow
        if ($null -ne $window) {
            return [pscustomobject]@{ Window = $window; OpenedByScript = $true }
        }
    }
    throw "Opened $SettingsExe but its settings dialog did not appear."
}

function Find-ComboBoxes {
    param($Window)

    $condition = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
        [System.Windows.Automation.ControlType]::ComboBox
    )
    return $Window.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)
}

function Find-SampleRateCombo {
    param($Window)

    foreach ($combo in Find-ComboBoxes -Window $Window) {
        if ($combo.Current.Name -match '^\s*\d+(?:\.\d+)?\s*Hz\s*$') {
            return $combo
        }
    }

    # Control ID observed on the Fireface UCX driver 11/2026.
    $condition = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty,
        '1576'
    )
    $combo = $Window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
    if ($null -eq $combo) {
        throw 'Could not find the Sample Rate combo box in the RME settings dialog.'
    }
    return $combo
}

function Find-ComboByAutomationId {
    param($Window, [string]$Id)

    $condition = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty,
        $Id
    )
    return $Window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
}

function Get-ComboSelectedIndex {
    param([IntPtr]$Handle)

    return [RmeWdmReset.Native]::SendMessage(
        $Handle, $CB_GETCURSEL, [IntPtr]::Zero, [IntPtr]::Zero
    ).ToInt32()
}

function Read-ComboState {
    param([IntPtr]$Handle)

    $count = [RmeWdmReset.Native]::SendMessage(
        $Handle, $CB_GETCOUNT, [IntPtr]::Zero, [IntPtr]::Zero
    ).ToInt32()
    $selected = Get-ComboSelectedIndex -Handle $Handle
    $items = @()

    for ($i = 0; $i -lt $count; $i++) {
        $buffer = New-Object System.Text.StringBuilder 512
        [void][RmeWdmReset.Native]::SendMessage(
            $Handle, $CB_GETLBTEXT, [IntPtr]$i, $buffer
        )
        $items += $buffer.ToString()
    }

    return [pscustomobject]@{
        Handle        = $Handle
        SelectedIndex = $selected
        Items         = $items
        Enabled       = [RmeWdmReset.Native]::IsWindowEnabled($Handle)
    }
}

function ConvertTo-RateHz {
    param([string]$Text)

    if ($Text -match '(\d+(?:\.\d+)?)\s*Hz') {
        return [int][math]::Round([double]$matches[1])
    }
    return $null
}

function Find-IndexByRate {
    param($Items, [int]$Rate)

    for ($i = 0; $i -lt $Items.Count; $i++) {
        $itemRate = ConvertTo-RateHz -Text ([string]$Items[$i])
        if ($itemRate -eq $Rate) { return $i }
    }
    return -1
}

function Select-ComboIndexWithKeys {
    param($Window, [IntPtr]$Handle, [int]$Index)

    $current = Get-ComboSelectedIndex -Handle $Handle
    if ($current -lt 0) {
        throw 'Could not read the current Sample Rate selection.'
    }
    if ($current -eq $Index) {
        return $false
    }

    $dialogHandle = [IntPtr]$Window.Current.NativeWindowHandle
    [void][RmeWdmReset.Native]::SetForegroundWindow($dialogHandle)

    $style = [RmeWdmReset.Native]::GetWindowLong($Handle, -16) -band 0x3
    if ($style -eq 0x3) {
        # Dropdown list: CB_SHOWDROPDOWN opens it reliably.
        [void][RmeWdmReset.Native]::SendMessage($Handle, [uint32]0x014F, [IntPtr]1, [IntPtr]::Zero)
    } else {
        # Editable dropdown: clicking its arrow opens the list; clicking the body only focuses the edit box.
        $rect = New-Object RmeWdmReset.WindowRect
        [void][RmeWdmReset.Native]::GetWindowRect($Handle, [ref]$rect)
        [void][RmeWdmReset.Native]::SetCursorPos($rect.Right - 8, [int](($rect.Top + $rect.Bottom) / 2))
        [RmeWdmReset.Native]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)
        [RmeWdmReset.Native]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)
    }
    Start-Sleep -Milliseconds 60

    $delta = $Index - $current
    if ($delta -gt 0) {
        [System.Windows.Forms.SendKeys]::SendWait("{DOWN $delta}")
    } else {
        $upCount = [math]::Abs($delta)
        [System.Windows.Forms.SendKeys]::SendWait("{UP $upCount}")
    }
    Start-Sleep -Milliseconds 40

    # Enter accepts the highlighted item in the open dropdown.
    [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
    return $true
}

function Wait-ForComboIndex {
    param([IntPtr]$Handle, [int]$ExpectedIndex, [int]$TimeoutMs = 4000)

    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($watch.ElapsedMilliseconds -lt $TimeoutMs) {
        if ((Get-ComboSelectedIndex -Handle $Handle) -eq $ExpectedIndex) { return }
        Start-Sleep -Milliseconds 30
    }
    throw "Timed out waiting for the combo box to change (expected index $ExpectedIndex)."
}

function Wait-ForComboEnabled {
    param($Window, [string]$AutomationId, [int]$TimeoutMs = 6000)

    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($watch.ElapsedMilliseconds -lt $TimeoutMs) {
        $combo = Find-ComboByAutomationId -Window $Window -Id $AutomationId
        if ($null -ne $combo) {
            $handle = [IntPtr]$combo.Current.NativeWindowHandle
            if ([RmeWdmReset.Native]::IsWindowEnabled($handle)) { return }
        }
        Start-Sleep -Milliseconds 50
    }
    throw "The RME combo '$AutomationId' stayed greyed out. Close other ASIO apps and enable Auto Close in FL Studio, then retry."
}

function ConvertTo-BufferSamples {
    param([string]$Text)

    if ($Text -match '(\d+)\s*Samples') {
        return [int]$matches[1]
    }
    return $null
}

function Find-IndexBySamples {
    param($Items, [int]$Samples)

    for ($i = 0; $i -lt $Items.Count; $i++) {
        if ((ConvertTo-BufferSamples -Text ([string]$Items[$i])) -eq $Samples) {
            return $i
        }
    }
    return -1
}

function Show-BufferMenu {
    param($Options, [int]$SelectedSamples)

    $cursor = 0
    for ($i = 0; $i -lt $Options.Count; $i++) {
        if ($Options[$i].Samples -eq $SelectedSamples) {
            $cursor = $i
            break
        }
    }

    $console = [IntPtr]::Zero
    try { $console = [RmeWdmReset.Native]::GetConsoleWindow() } catch { }
    if ($console -ne [IntPtr]::Zero) {
        [void][RmeWdmReset.Native]::SetForegroundWindow($console)
    }
    $Host.UI.RawUI.WindowTitle = 'RME WDM Reset'

    while ($true) {
        try { [Console]::Clear() } catch { }
        Write-Host 'RME WDM Reset'
        Write-Host 'Select the ASIO buffer size to apply.'
        Write-Host 'Up/Down + Enter, or press the number key. Esc cancels.'
        Write-Host ''

        for ($i = 0; $i -lt $Options.Count; $i++) {
            $marker = if ($i -eq $cursor) { '>' } else { ' ' }
            $option = $Options[$i]
            Write-Host (" {0} {1,2}. {2}" -f $marker, ($i + 1), $option.Label)
        }

        Write-Host ''
        $key = [Console]::ReadKey($true)
        switch ($key.Key) {
            'UpArrow' {
                if ($cursor -gt 0) { $cursor-- }
            }
            'DownArrow' {
                if ($cursor -lt $Options.Count - 1) { $cursor++ }
            }
            'Enter' {
                return $Options[$cursor]
            }
            'Escape' {
                return $null
            }
            default {
                if ($key.Key -ge [ConsoleKey]::D0 -and $key.Key -le [ConsoleKey]::D9) {
                    $number = [int][char]$key.KeyChar - [int][char]'0'
                    if ($number -ge 1 -and $number -le $Options.Count) {
                        return $Options[$number - 1]
                    }
                }
            }
        }
    }
}

function Close-SettingsDialog {
    param($Window, [switch]$KeepOpen, [switch]$Cancel)

    if ($KeepOpen) { return }

    $handle = [IntPtr]$Window.Current.NativeWindowHandle
    $buttonId = if ($Cancel) { 2 } else { 1 }
    $button = [RmeWdmReset.Native]::GetDlgItem($handle, $buttonId)
    if ($button -ne [IntPtr]::Zero) {
        [void][RmeWdmReset.Native]::SendMessage(
            $button, $BM_CLICK, [IntPtr]::Zero, [IntPtr]::Zero
        )
    } else {
        [void][RmeWdmReset.Native]::SendMessage(
            $handle, $WM_CLOSE, [IntPtr]::Zero, [IntPtr]::Zero
        )
    }
}

function Wait-ForSettingsWindowClosed {
    param([int]$TimeoutMs = 4000)

    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($watch.ElapsedMilliseconds -lt $TimeoutMs) {
        if ($null -eq (Find-SettingsWindow)) { return }
        Start-Sleep -Milliseconds 50
    }
    throw 'Fireface USB Settings did not close after the sample-rate change.'
}

function Read-SampleRateStateFromDialog {
    $context = Ensure-SettingsWindow -NoLaunch:$NoLaunch
    try {
        $sampleRate = Find-SampleRateCombo -Window $context.Window
        $state = Read-ComboState -Handle ([IntPtr]$sampleRate.Current.NativeWindowHandle)
        if ($state.SelectedIndex -lt 0 -or $state.SelectedIndex -ge $state.Items.Count) {
            throw 'Could not read the current sample rate from the RME settings dialog.'
        }

        $rate = ConvertTo-RateHz -Text ([string]$state.Items[$state.SelectedIndex])
        if (-not $rate) {
            throw "Could not parse the current sample rate: '$($state.Items[$state.SelectedIndex])'"
        }

        return [pscustomobject]@{
            Rate    = $rate
            Items   = $state.Items
            Enabled = $state.Enabled
        }
    } finally {
        Close-SettingsDialog -Window $context.Window -Cancel
        Wait-ForSettingsWindowClosed
    }
}

function Set-SampleRateThroughDialog {
    param([int]$TargetRate)

    $context = Ensure-SettingsWindow -NoLaunch:$NoLaunch
    $closeAttempted = $false
    try {
        $sampleRate = Find-SampleRateCombo -Window $context.Window
        $handle = [IntPtr]$sampleRate.Current.NativeWindowHandle
        $state = Read-ComboState -Handle $handle

        if (-not $state.Enabled) {
            throw 'Sample Rate is greyed out. Close other ASIO apps, enable Auto Close in FL Studio, open the RME settings, then retry.'
        }

        $targetIndex = Find-IndexByRate -Items $state.Items -Rate $TargetRate
        if ($targetIndex -lt 0) {
            throw "Sample rate $TargetRate Hz is not offered by the driver."
        }

        Select-ComboIndexWithKeys -Window $context.Window -Handle $handle -Index $targetIndex | Out-Null

        # The dialog stays open after the dropdown selection; OK commits it.
        $closeAttempted = $true
        Close-SettingsDialog -Window $context.Window
        Wait-ForSettingsWindowClosed
    } catch {
        if (-not $closeAttempted) {
            Close-SettingsDialog -Window $context.Window -Cancel
        }
        throw
    }
}

function Invoke-Probe {
    $context = Ensure-SettingsWindow -NoLaunch:$NoLaunch
    try {
        $sampleRate = Find-SampleRateCombo -Window $context.Window
        $state = Read-ComboState -Handle ([IntPtr]$sampleRate.Current.NativeWindowHandle)
        $current = if ($state.SelectedIndex -ge 0 -and $state.SelectedIndex -lt $state.Items.Count) {
            $state.Items[$state.SelectedIndex]
        } else {
            '<unknown>'
        }

        Write-Host "Sample Rate combo : $current"
        Write-Host "Enabled           : $($state.Enabled)"
        Write-Host "Available rates   : $($state.Items -join ', ')"

        $buffer = Find-ComboByAutomationId -Window $context.Window -Id '1536'
        if ($null -ne $buffer) {
            $bufferState = Read-ComboState -Handle ([IntPtr]$buffer.Current.NativeWindowHandle)
            $bufferValue = if ($bufferState.SelectedIndex -ge 0 -and $bufferState.SelectedIndex -lt $bufferState.Items.Count) {
                $bufferState.Items[$bufferState.SelectedIndex]
            } else {
                '<unknown>'
            }
            Write-Host "Buffer Size combo : $bufferValue"
        }

        $wdm = Find-ComboByAutomationId -Window $context.Window -Id '1566'
        if ($null -ne $wdm) {
            $wdmState = Read-ComboState -Handle ([IntPtr]$wdm.Current.NativeWindowHandle)
            $wdmValue = if ($wdmState.SelectedIndex -ge 0 -and $wdmState.SelectedIndex -lt $wdmState.Items.Count) {
                $wdmState.Items[$wdmState.SelectedIndex]
            } else {
                '<unknown>'
            }
            Write-Host "WDM Devices combo : $wdmValue"
        }

        if (-not $state.Enabled) {
            Write-Host ''
            Write-Host 'Sample Rate is greyed out: an ASIO client is holding the driver.'
            Write-Host 'Close other ASIO apps and enable Auto Close in FL Studio, then retry.'
        }
    } finally {
        Close-SettingsDialog -Window $context.Window -KeepOpen:$KeepOpen
    }
}

function Get-DigiCheckInstances {
    $instances = Get-CimInstance Win32_Process -Filter "Name = 'digicheck.exe'" -ErrorAction SilentlyContinue
    return @($instances | ForEach-Object {
        [pscustomobject]@{
            ProcessId     = [int]$_.ProcessId
            ExecutablePath = $_.ExecutablePath
        }
    })
}

function Stop-DigiCheckInstances {
    param($Instances)

    foreach ($instance in $Instances) {
        try {
            Stop-Process -Id $instance.ProcessId -Force -ErrorAction Stop
        } catch {
            if ($null -ne (Get-Process -Id $instance.ProcessId -ErrorAction SilentlyContinue)) {
                throw "Could not stop DigiCheck process $($instance.ProcessId): $($_.Exception.Message)"
            }
        }
    }

    foreach ($instance in $Instances) {
        Wait-Process -Id $instance.ProcessId -Timeout 5 -ErrorAction SilentlyContinue
    }
}

function Restore-DigiCheckInstances {
    param($Instances)

    foreach ($instance in $Instances) {
        if ([string]::IsNullOrWhiteSpace($instance.ExecutablePath)) { continue }
        if (-not (Test-Path -LiteralPath $instance.ExecutablePath)) { continue }
        Start-Process -FilePath $instance.ExecutablePath | Out-Null
    }
}

function Invoke-SampleRateStepUpInWindow {
    param($Window)

    $combo = Find-SampleRateCombo -Window $Window
    $handle = [IntPtr]$combo.Current.NativeWindowHandle
    $state = Read-ComboState -Handle $handle

    if (-not $state.Enabled) {
        throw 'Sample Rate is greyed out. Close other ASIO apps, enable Auto Close in FL Studio, then retry.'
    }
    if ($state.SelectedIndex -lt 0 -or $state.SelectedIndex -ge $state.Items.Count) {
        throw 'Could not read the current sample rate from the RME settings dialog.'
    }

    $originalRate = ConvertTo-RateHz -Text ([string]$state.Items[$state.SelectedIndex])
    if (-not $originalRate) {
        throw "Could not parse the current sample rate: '$($state.Items[$state.SelectedIndex])'"
    }

    # Step to the next offered rate; wrap to the lowest one at the top of the list.
    $targetIndex = $state.SelectedIndex + 1
    if ($targetIndex -ge $state.Items.Count) { $targetIndex = 0 }
    $targetRate = ConvertTo-RateHz -Text ([string]$state.Items[$targetIndex])
    if (-not $targetRate) {
        throw "Could not parse the target sample rate: '$($state.Items[$targetIndex])'"
    }

    # FL Studio reclaims the ASIO driver when the settings dialog closes and
    # restores its own project rate. One committed upward change is enough: it
    # rebuilds the WDM devices, and FL puts the original rate back. Do not
    # switch the rate back here, and do not wait for a second change.
    Write-Host "Sample rate : $originalRate Hz -> $targetRate Hz (FL restores $originalRate Hz)"

    Select-ComboIndexWithKeys -Window $Window -Handle $handle -Index $targetIndex | Out-Null
    Wait-ForComboIndex -Handle $handle -ExpectedIndex $targetIndex

    $after = Read-ComboState -Handle $handle
    $afterRate = ConvertTo-RateHz -Text ([string]$after.Items[$after.SelectedIndex])
    if ($afterRate -ne $targetRate) {
        throw "RME is at $afterRate Hz after the change, expected $targetRate Hz."
    }

    return [pscustomobject]@{
        OriginalRate = $originalRate
        TargetRate   = $targetRate
    }
}

function Invoke-OneSessionReset {
    param($Window, [int]$BufferIndex = -1)

    Wait-ForComboEnabled -Window $Window -AutomationId '1576'

    try {
        $bufferLabel = $null
        if ($BufferIndex -ge 0) {
            $bufferCombo = Find-ComboByAutomationId -Window $Window -Id '1536'
            if ($null -eq $bufferCombo) {
                throw 'Could not find the Buffer Size combo box in the RME settings dialog.'
            }
            $bufferState = Read-ComboState -Handle ([IntPtr]$bufferCombo.Current.NativeWindowHandle)
            if (-not $bufferState.Enabled) {
                throw 'Buffer Size is greyed out. Close other ASIO apps, enable Auto Close in FL Studio, then retry.'
            }
            if ($BufferIndex -ge $bufferState.Items.Count) {
                throw "Buffer size index $BufferIndex is not available."
            }

            $targetSamples = ConvertTo-BufferSamples -Text ([string]$bufferState.Items[$BufferIndex])
            if (-not $targetSamples) {
                throw "Could not parse the requested buffer size: '$($bufferState.Items[$BufferIndex])'"
            }

            for ($attempt = 1; $attempt -le 2; $attempt++) {
                $bufferCombo = Find-ComboByAutomationId -Window $Window -Id '1536'
                $bufferHandle = [IntPtr]$bufferCombo.Current.NativeWindowHandle
                $currentState = Read-ComboState -Handle $bufferHandle
                $targetIndex = Find-IndexBySamples -Items $currentState.Items -Samples $targetSamples
                if ($targetIndex -lt 0) {
                    throw "Buffer size $targetSamples samples is no longer offered by the driver."
                }
                if ($currentState.SelectedIndex -eq $targetIndex) { break }

                Select-ComboIndexWithKeys -Window $Window -Handle $bufferHandle -Index $targetIndex | Out-Null
                Wait-ForComboIndex -Handle $bufferHandle -ExpectedIndex $targetIndex
                Start-Sleep -Milliseconds 40
            }

            $bufferCombo = Find-ComboByAutomationId -Window $Window -Id '1536'
            $finalBufferState = Read-ComboState -Handle ([IntPtr]$bufferCombo.Current.NativeWindowHandle)
            $finalSamples = ConvertTo-BufferSamples -Text ([string]$finalBufferState.Items[$finalBufferState.SelectedIndex])
            if ($finalSamples -ne $targetSamples) {
                throw "RME is at $finalSamples samples after the buffer change, expected $targetSamples."
            }
            $bufferLabel = [string]$finalBufferState.Items[$finalBufferState.SelectedIndex]
        }

        $step = Invoke-SampleRateStepUpInWindow -Window $Window
        Close-SettingsDialog -Window $Window
        if ($DelayMs -gt 0) { Start-Sleep -Milliseconds $DelayMs }
        Wait-ForSettingsWindowClosed

        if ($bufferLabel) {
            $message = "Done: buffer $($bufferLabel.Trim()), sample rate $($step.OriginalRate) -> $($step.TargetRate) Hz"
        } else {
            $message = "Reset complete: $($step.OriginalRate) Hz -> $($step.TargetRate) Hz"
        }
        Write-Host $message
        return $message
    } catch {
        # Nothing is committed until OK, so cancel any pending dialog edits.
        if ($null -ne (Find-SettingsWindow)) {
            try {
                Close-SettingsDialog -Window $Window -Cancel
                Wait-ForSettingsWindowClosed
            } catch { }
        }
        throw
    }
}

function Invoke-Reset {
    param([switch]$NoLaunch)

    $context = Ensure-SettingsWindow -NoLaunch:$NoLaunch
    return Invoke-OneSessionReset -Window $context.Window -BufferIndex -1
}

function Invoke-Configure {
    $digiCheckInstances = @(Get-DigiCheckInstances)

    try {
        if ($digiCheckInstances.Count -gt 0) {
            Write-Host "Closing $($digiCheckInstances.Count) DigiCheck instance(s)..."
            Stop-DigiCheckInstances -Instances $digiCheckInstances
        }

        $context = Ensure-SettingsWindow -NoLaunch:$NoLaunch
        Wait-ForComboEnabled -Window $context.Window -AutomationId '1576'
        Wait-ForComboEnabled -Window $context.Window -AutomationId '1536'
        $bufferCombo = Find-ComboByAutomationId -Window $context.Window -Id '1536'
        if ($null -eq $bufferCombo) {
            throw 'Could not find the Buffer Size combo box in the RME settings dialog.'
        }
        $bufferHandle = [IntPtr]$bufferCombo.Current.NativeWindowHandle
        $bufferState = Read-ComboState -Handle $bufferHandle
        if (-not $bufferState.Enabled) {
            throw 'Buffer Size is greyed out. Close other ASIO apps, enable Auto Close in FL Studio, then retry.'
        }

        $options = @()
        for ($i = 0; $i -lt $bufferState.Items.Count; $i++) {
            $samples = ConvertTo-BufferSamples -Text ([string]$bufferState.Items[$i])
            if ($samples) {
                $options += [pscustomobject]@{
                    Index   = $i
                    Samples = $samples
                    Label   = ([string]$bufferState.Items[$i]).Trim()
                }
            }
        }
        if ($options.Count -eq 0) {
            throw 'No buffer sizes could be read from the RME settings dialog.'
        }
        $options = @($options | Sort-Object Samples)

        $currentSamples = ConvertTo-BufferSamples -Text ([string]$bufferState.Items[$bufferState.SelectedIndex])
        if ($BufferSize -gt 0) {
            $chosen = $options | Where-Object { $_.Samples -eq $BufferSize } | Select-Object -First 1
            if ($null -eq $chosen) {
                throw "Buffer size $BufferSize samples is not offered by the driver."
            }
        } else {
            $chosen = Show-BufferMenu -Options $options -SelectedSamples $currentSamples
        }

        if ($null -eq $chosen) {
            Close-SettingsDialog -Window $context.Window -Cancel
            Write-Host 'Cancelled; no changes applied.'
            return
        }

        return Invoke-OneSessionReset -Window $context.Window -BufferIndex $chosen.Index
    } finally {
        if ($digiCheckInstances.Count -gt 0) {
            Write-Host "Reopening $($digiCheckInstances.Count) DigiCheck instance(s)..."
            Restore-DigiCheckInstances -Instances $digiCheckInstances
        }
    }
}

function Invoke-SetRate {
    param([int]$TargetRate)

    $originalRate = $null
    try {
        $before = Read-SampleRateStateFromDialog
        $originalRate = $before.Rate
        Set-SampleRateThroughDialog -TargetRate $TargetRate
        Start-Sleep -Milliseconds 100

        $after = Read-SampleRateStateFromDialog
        if ($after.Rate -ne $TargetRate) {
            throw "RME is at $($after.Rate) Hz, expected $TargetRate Hz."
        }

        $message = "Sample rate set: $originalRate Hz -> $TargetRate Hz"
        Write-Host $message
        return $message
    } catch {
        $primaryMessage = $_.Exception.Message
        if ($originalRate) {
            $restoreError = $null
            try {
                $current = Read-SampleRateStateFromDialog
                if ($current.Rate -ne $originalRate) {
                    Set-SampleRateThroughDialog -TargetRate $originalRate
                }
            } catch {
                $restoreError = $_.Exception.Message
            }
            if ($restoreError) {
                throw "$primaryMessage`nFailed to restore original sample rate: $restoreError"
            }
        }
        throw
    }
}

function Show-ToolUi {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'RME WDM Reset'
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.ClientSize = New-Object System.Drawing.Size(360, 130)

    $button = New-Object System.Windows.Forms.Button
    $button.Text = 'Reset WDM devices'
    $button.Location = New-Object System.Drawing.Point(20, 20)
    $button.Size = New-Object System.Drawing.Size(320, 40)

    $status = New-Object System.Windows.Forms.Label
    $status.Location = New-Object System.Drawing.Point(20, 75)
    $status.Size = New-Object System.Drawing.Size(320, 40)
    $status.Text = 'Close other ASIO apps, then enable Auto Close in FL Studio.'
    $status.TextAlign = 'MiddleLeft'

    $button.add_Click({
        $button.Enabled = $false
        $status.Text = 'Working...'
        [System.Windows.Forms.Application]::DoEvents()
        try {
            $result = Invoke-Reset -NoLaunch:$script:NoLaunch
            $status.Text = $result
        } catch {
            $status.Text = $_.Exception.Message
            [System.Windows.Forms.MessageBox]::Show(
                $_.Exception.Message,
                'RME WDM Reset',
                'OK',
                'Exclamation'
            )
        } finally {
            $button.Enabled = $true
        }
    })

    $form.Controls.Add($button)
    $form.Controls.Add($status)
    [void]$form.ShowDialog()
}

$script:DelayMs = $DelayMs
$script:KeepOpen = [bool]$KeepOpen
$script:NoLaunch = [bool]$NoLaunch

switch ($Action) {
    'Configure' { Invoke-Configure | Out-Null }
    'Probe' { Invoke-Probe }
    'Reset' { Invoke-Reset | Out-Null }
    'Ui' { Show-ToolUi }
    'SetRate' {
        if ($Rate -le 0) {
            throw 'SetRate requires -Rate in Hz, for example -Rate 44100.'
        }
        Invoke-SetRate -TargetRate $Rate | Out-Null
    }
}

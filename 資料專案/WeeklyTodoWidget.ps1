Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ErrorActionPreference = 'Stop'
trap {
    [System.Windows.Forms.MessageBox]::Show(
        "小工具啟動失敗：$($_.Exception.Message)",
        '每週待辦事項',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
    exit 1
}

$nativeTypes = @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class WeeklyTodoNative
{
    private delegate bool EnumWindowsProc(IntPtr window, IntPtr parameter);

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    private static extern IntPtr FindWindow(string className, string windowName);

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    private static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string className, string windowName);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr parameter);

    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    private static extern IntPtr SendMessageTimeout(IntPtr window, uint message, IntPtr wParam, IntPtr lParam,
        uint flags, uint timeout, out IntPtr result);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SetParent(IntPtr child, IntPtr parent);

    [DllImport("user32.dll", EntryPoint = "GetWindowLongW", SetLastError = true)]
    private static extern int GetWindowLong(IntPtr window, int index);

    [DllImport("user32.dll", EntryPoint = "SetWindowLongW", SetLastError = true)]
    private static extern int SetWindowLong(IntPtr window, int index, int value);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetWindowPos(IntPtr window, IntPtr insertAfter, int x, int y, int width, int height, uint flags);

    [DllImport("user32.dll")]
    private static extern IntPtr GetParent(IntPtr window);

    public static IntPtr GetParentWindow(IntPtr window)
    {
        return GetParent(window);
    }

    public static IntPtr AttachToDesktop(IntPtr window)
    {
        IntPtr programManager = FindWindow("Progman", null);
        if (programManager == IntPtr.Zero)
            return IntPtr.Zero;

        IntPtr ignored;
        SendMessageTimeout(programManager, 0x052C, new IntPtr(0xD), new IntPtr(1), 0, 1000, out ignored);

        IntPtr desktopWorker = IntPtr.Zero;
        IntPtr desktopView = IntPtr.Zero;
        EnumWindows(delegate(IntPtr topWindow, IntPtr parameter)
        {
            IntPtr view = FindWindowEx(topWindow, IntPtr.Zero, "SHELLDLL_DefView", null);
            if (view == IntPtr.Zero)
                return true;

            desktopView = view;
            desktopWorker = FindWindowEx(IntPtr.Zero, topWindow, "WorkerW", null);
            return false;
        }, IntPtr.Zero);

        if (desktopView == IntPtr.Zero)
            return IntPtr.Zero;

        if (desktopWorker == IntPtr.Zero)
            desktopWorker = desktopView;

        SetParent(window, desktopWorker);
        int style = GetWindowLong(window, -16);
        style = (style & unchecked((int)~0x80000000)) | 0x40000000;
        SetWindowLong(window, -16, style);
        if (GetParent(window) != desktopWorker)
            return IntPtr.Zero;
        return desktopWorker;
    }

    public static void Position(IntPtr window, int x, int y, int width, int height)
    {
        SetWindowPos(window, IntPtr.Zero, x, y, width, height, 0x0010 | 0x0200 | 0x0040);
    }
}

public class WeeklyTodoSolidPanel : Panel
{
    protected override void OnPaintBackground(PaintEventArgs e)
    {
        e.Graphics.Clear(BackColor);
    }
}

public class WeeklyTodoSolidLabel : Label
{
    protected override void OnPaintBackground(PaintEventArgs e)
    {
        e.Graphics.Clear(BackColor);
    }
}

public class WeeklyTodoSolidButton : Button
{
    public WeeklyTodoSolidButton()
    {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true);
        UseVisualStyleBackColor = false;
        FlatStyle = FlatStyle.Flat;
    }

    protected override void OnPaintBackground(PaintEventArgs e)
    {
        e.Graphics.Clear(BackColor);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        e.Graphics.Clear(BackColor);
        TextRenderer.DrawText(
            e.Graphics,
            Text,
            Font,
            ClientRectangle,
            ForeColor,
            TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine
        );
    }
}

public class WeeklyTodoForm : Form
{
    protected override bool ShowWithoutActivation
    {
        get { return true; }
    }

    protected override CreateParams CreateParams
    {
        get
        {
            CreateParams parameters = base.CreateParams;
            parameters.ExStyle |= 0x00000080 | 0x08000000;
            return parameters;
        }
    }

    protected override void WndProc(ref Message message)
    {
        if (message.Msg == 0x0021)
        {
            message.Result = new IntPtr(3);
            return;
        }
        base.WndProc(ref message);
    }
}
'@
Add-Type -TypeDefinition $nativeTypes -ReferencedAssemblies @(
    [System.Windows.Forms.Form].Assembly.Location,
    [System.Drawing.Point].Assembly.Location
)

[System.Windows.Forms.Application]::EnableVisualStyles()

$script:dataDirectory = Join-Path $env:APPDATA 'WeeklyTodoWidget'
$script:dataFile = Join-Path $script:dataDirectory 'todos.json'
$script:tasks = New-Object 'System.Collections.Generic.List[object]'
$script:lastResetWeek = $null
$script:widgetLocation = New-Object System.Drawing.Point(40, 40)
$script:widgetSize = New-Object System.Drawing.Size(340, 420)
$script:hasSavedPosition = $false
$script:desktopParent = [IntPtr]::Zero
$script:startupRegistryPath = 'Software\Microsoft\Windows\CurrentVersion\Run'
$script:startupValueName = 'WeeklyTodoWidget'
$script:appScriptPath = $PSCommandPath

if (Test-Path -LiteralPath $script:dataFile) {
    try {
        $savedData = Get-Content -LiteralPath $script:dataFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($savedTask in @($savedData.tasks)) {
            if ($savedTask.text -is [string] -and -not [string]::IsNullOrWhiteSpace($savedTask.text)) {
                $script:tasks.Add([pscustomobject]@{
                    text = $savedTask.text
                    done = [bool]$savedTask.done
                })
            }
        }
        if ($savedData.lastResetWeek -match '^\d{4}-\d{2}-\d{2}$') {
            $script:lastResetWeek = [datetime]::ParseExact(
                $savedData.lastResetWeek,
                'yyyy-MM-dd',
                [System.Globalization.CultureInfo]::InvariantCulture
            )
        }
        if ($savedData.position -and $savedData.position.x -is [int] -and $savedData.position.y -is [int]) {
            $script:widgetLocation = New-Object System.Drawing.Point($savedData.position.x, $savedData.position.y)
            $script:hasSavedPosition = $true
        }
        if ($savedData.size -and $savedData.size.width -is [int] -and $savedData.size.height -is [int]) {
            $width = [Math]::Max(280, [Math]::Min(600, $savedData.size.width))
            $height = [Math]::Max(260, [Math]::Min(800, $savedData.size.height))
            $script:widgetSize = New-Object System.Drawing.Size($width, $height)
        }
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            "無法讀取待辦事項：$($_.Exception.Message)`r`n原始檔案：$script:dataFile",
            '讀取失敗',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
}

function Get-MondayStart([datetime]$date) {
    $daysSinceMonday = (([int]$date.DayOfWeek + 6) % 7)
    return $date.Date.AddDays(-$daysSinceMonday)
}

function Get-AutoStartEnabled {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:startupRegistryPath, $false)
    if ($null -eq $key) {
        return $false
    }
    try {
        return ($null -ne $key.GetValue($script:startupValueName, $null))
    }
    finally {
        $key.Dispose()
    }
}

function Set-AutoStart([bool]$enabled) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:startupRegistryPath)
    if ($null -eq $key) {
        throw '無法開啟目前使用者的開機啟動登錄機碼。'
    }
    try {
        if ($enabled) {
            $scriptPath = [System.IO.Path]::GetFullPath($script:appScriptPath)
            $powershellPath = Join-Path $PSHOME 'powershell.exe'
            $command = '"' + $powershellPath + '" -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $scriptPath + '"'
            $key.SetValue($script:startupValueName, $command, [Microsoft.Win32.RegistryValueKind]::String)
        }
        else {
            $key.DeleteValue($script:startupValueName, $false)
        }
    }
    finally {
        $key.Dispose()
    }
}

function Save-Tasks {
    try {
        if (-not (Test-Path -LiteralPath $script:dataDirectory)) {
            New-Item -ItemType Directory -Path $script:dataDirectory -Force -ErrorAction Stop | Out-Null
        }
        if ($null -eq $script:lastResetWeek) {
            $script:lastResetWeek = (Get-MondayStart (Get-Date))
        }
        $position = $script:widgetLocation
        $size = $script:widgetSize
        if ($script:form) {
            $position = $script:form.Location
            $size = $script:form.Size
        }
        $data = @{
            tasks = @($script:tasks | ForEach-Object {
                @{ text = $_.text; done = [bool]$_.done }
            })
            lastResetWeek = $script:lastResetWeek.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
            position = @{ x = $position.X; y = $position.Y }
            size = @{ width = $size.Width; height = $size.Height }
        }
        $json = ConvertTo-Json -InputObject $data -Depth 4
        [System.IO.File]::WriteAllText($script:dataFile, $json, [System.Text.UTF8Encoding]::new($false))
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            "無法儲存待辦事項：$($_.Exception.Message)",
            '儲存失敗',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
}

$script:form = New-Object WeeklyTodoForm
$script:form.Text = '每週待辦事項'
$script:form.StartPosition = 'Manual'
$script:form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$script:form.Location = $script:widgetLocation
$script:form.Size = $script:widgetSize
$script:form.MinimumSize = New-Object System.Drawing.Size(280, 260)
$script:form.MaximumSize = New-Object System.Drawing.Size(600, 800)
$script:form.BackColor = [System.Drawing.Color]::White
$script:form.Opacity = 1.0
$script:form.Font = New-Object System.Drawing.Font('Microsoft JhengHei UI', 10)
$script:form.ShowInTaskbar = $false
if (-not $script:hasSavedPosition) {
    $workArea = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $script:form.Location = New-Object System.Drawing.Point(
        ($workArea.Right - $script:widgetSize.Width - 16),
        ($workArea.Top + 40)
    )
}

$layout = New-Object System.Windows.Forms.TableLayoutPanel
$layout.Dock = [System.Windows.Forms.DockStyle]::Fill
$layout.Padding = New-Object System.Windows.Forms.Padding(16, 12, 16, 12)
$layout.BackColor = [System.Drawing.Color]::White
$layout.ColumnCount = 1
$layout.RowCount = 4
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 56)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 42)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
[void]$layout.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 28)))
$script:form.Controls.Add($layout)

$header = New-Object WeeklyTodoSolidPanel
$header.Dock = [System.Windows.Forms.DockStyle]::Fill
$header.BackColor = [System.Drawing.Color]::Black
$layout.Controls.Add($header, 0, 0)

$title = New-Object WeeklyTodoSolidLabel
$title.Text = '本週待辦'
$title.Font = New-Object System.Drawing.Font('Microsoft JhengHei UI', 17, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = [System.Drawing.Color]::White
$title.BackColor = [System.Drawing.Color]::Black
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(0, 2)
$header.Controls.Add($title)

$subtitle = New-Object WeeklyTodoSolidLabel
$subtitle.Text = '新增、勾選，進度會自動儲存'
$subtitle.Font = New-Object System.Drawing.Font('Microsoft JhengHei UI', 9)
$subtitle.ForeColor = [System.Drawing.Color]::White
$subtitle.BackColor = [System.Drawing.Color]::Black
$subtitle.AutoSize = $true
$subtitle.Location = New-Object System.Drawing.Point(2, 34)
$header.Controls.Add($subtitle)
$header.Cursor = [System.Windows.Forms.Cursors]::SizeAll
$title.Cursor = [System.Windows.Forms.Cursors]::SizeAll
$subtitle.Cursor = [System.Windows.Forms.Cursors]::SizeAll

$addPanel = New-Object System.Windows.Forms.TableLayoutPanel
$addPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$addPanel.BackColor = [System.Drawing.Color]::White
$addPanel.ColumnCount = 1
$addPanel.RowCount = 1
$layout.Controls.Add($addPanel, 0, 1)

$addButton = New-Object WeeklyTodoSolidButton
$addButton.Text = '＋ 新增待辦'
$addButton.Dock = [System.Windows.Forms.DockStyle]::Fill
$addButton.Margin = New-Object System.Windows.Forms.Padding(0, 2, 0, 2)
$addButton.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$addButton.FlatAppearance.BorderSize = 1
$addButton.FlatAppearance.BorderColor = [System.Drawing.Color]::Black
$addButton.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(45, 45, 45)
$addButton.FlatAppearance.MouseDownBackColor = [System.Drawing.Color]::FromArgb(80, 80, 80)
$addButton.UseVisualStyleBackColor = $false
$addButton.BackColor = [System.Drawing.Color]::Black
$addButton.ForeColor = [System.Drawing.Color]::White
$addButton.Cursor = [System.Windows.Forms.Cursors]::Hand
$addPanel.Controls.Add($addButton, 0, 0)

$listPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$listPanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$listPanel.BackColor = [System.Drawing.Color]::White
$listPanel.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
$listPanel.WrapContents = $false
$listPanel.AutoScroll = $true
$listPanel.Padding = New-Object System.Windows.Forms.Padding(0, 8, 4, 0)
$listPanel.Margin = New-Object System.Windows.Forms.Padding(0)
$layout.Controls.Add($listPanel, 0, 2)

$footer = New-Object System.Windows.Forms.Panel
$footer.Dock = [System.Windows.Forms.DockStyle]::Fill
$footer.BackColor = [System.Drawing.Color]::White
$layout.Controls.Add($footer, 0, 3)

$status = New-Object System.Windows.Forms.Label
$status.AutoSize = $true
$status.Location = New-Object System.Drawing.Point(0, 11)
$status.Font = New-Object System.Drawing.Font('Microsoft JhengHei UI', 9)
$status.ForeColor = [System.Drawing.Color]::Black
$footer.Controls.Add($status)

$resizeGrip = New-Object System.Windows.Forms.Label
$resizeGrip.Text = '◢'
$resizeGrip.AutoSize = $true
$resizeGrip.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
$resizeGrip.Location = New-Object System.Drawing.Point(282, 2)
$resizeGrip.ForeColor = [System.Drawing.Color]::Black
$resizeGrip.Cursor = [System.Windows.Forms.Cursors]::SizeNWSE
$footer.Controls.Add($resizeGrip)

function Update-TaskList {
    $listPanel.SuspendLayout()
    foreach ($oldControl in @($listPanel.Controls)) {
        $oldControl.Dispose()
    }
    $listPanel.Controls.Clear()

    foreach ($task in $script:tasks) {
        $row = New-Object System.Windows.Forms.TableLayoutPanel
        $row.ColumnCount = 3
        $row.RowCount = 1
        $row.Width = [Math]::Max(220, $listPanel.ClientSize.Width - 16)
        $row.Height = 48
        $row.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 8)
        $row.Padding = New-Object System.Windows.Forms.Padding(8, 4, 6, 4)
        $row.BackColor = [System.Drawing.Color]::White
        [void]$row.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 30)))
        [void]$row.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
        [void]$row.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 34)))

        $check = New-Object System.Windows.Forms.CheckBox
        $check.Dock = [System.Windows.Forms.DockStyle]::Fill
        $check.Margin = New-Object System.Windows.Forms.Padding(2, 5, 0, 0)
        $check.Checked = [bool]$task.done
        $check.Tag = $task
        $check.Add_CheckedChanged({
            param($sender, $eventArgs)
            $changedTask = $sender.Tag
            $changedTask.done = $sender.Checked
            Save-Tasks
            Update-TaskList
        })
        $row.Controls.Add($check, 0, 0)

        $text = New-Object System.Windows.Forms.Label
        $text.Text = $task.text
        $text.Dock = [System.Windows.Forms.DockStyle]::Fill
        $text.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
        $text.AutoEllipsis = $true
        $text.Tag = $task
        if ($task.done) {
            $text.ForeColor = [System.Drawing.Color]::FromArgb(65, 65, 65)
            $text.Font = New-Object System.Drawing.Font('Microsoft JhengHei UI', 10, [System.Drawing.FontStyle]::Strikeout)
        }
        else {
            $text.ForeColor = [System.Drawing.Color]::Black
        }
        $text.BackColor = [System.Drawing.Color]::White
        $row.Controls.Add($text, 1, 0)

        $delete = New-Object System.Windows.Forms.Button
        $delete.Text = '×'
        $delete.Dock = [System.Windows.Forms.DockStyle]::Fill
        $delete.Margin = New-Object System.Windows.Forms.Padding(2, 3, 0, 3)
        $delete.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
        $delete.FlatAppearance.BorderSize = 0
        $delete.UseVisualStyleBackColor = $false
        $delete.ForeColor = [System.Drawing.Color]::Black
        $delete.BackColor = [System.Drawing.Color]::White
        $delete.Font = New-Object System.Drawing.Font('Microsoft JhengHei UI', 14)
        $delete.Cursor = [System.Windows.Forms.Cursors]::Hand
        $delete.Tag = $task
        $delete.Add_Click({
            param($sender, $eventArgs)
            [void]$script:tasks.Remove($sender.Tag)
            Save-Tasks
            Update-TaskList
        })
        $row.Controls.Add($delete, 2, 0)

        if ($script:contextMenu) {
            $row.ContextMenuStrip = $script:contextMenu
            $check.ContextMenuStrip = $script:contextMenu
            $text.ContextMenuStrip = $script:contextMenu
            $delete.ContextMenuStrip = $script:contextMenu
        }
        $listPanel.Controls.Add($row)
    }

    $completed = @($script:tasks | Where-Object { $_.done }).Count
    $status.Text = "$completed / $($script:tasks.Count) 項已完成"

    if ($script:tasks.Count -eq 0) {
        $empty = New-Object System.Windows.Forms.Label
        $empty.Text = '目前沒有待辦事項，新增一項開始吧。'
        $empty.ForeColor = [System.Drawing.Color]::FromArgb(65, 65, 65)
        $empty.BackColor = [System.Drawing.Color]::White
        $empty.Font = New-Object System.Drawing.Font('Microsoft JhengHei UI', 9)
        $empty.AutoSize = $true
        $empty.Margin = New-Object System.Windows.Forms.Padding(4, 12, 0, 0)
        $listPanel.Controls.Add($empty)
    }

    $listPanel.ResumeLayout()
}

function Add-NewTask {
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = '新增每週待辦'
    $dialog.StartPosition = 'CenterScreen'
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.ClientSize = New-Object System.Drawing.Size(340, 112)
    $dialog.MinimizeBox = $false
    $dialog.MaximizeBox = $false
    $dialog.ShowInTaskbar = $false
    $dialog.Font = $script:form.Font

    $entry = New-Object System.Windows.Forms.TextBox
    $entry.Location = New-Object System.Drawing.Point(12, 12)
    $entry.Size = New-Object System.Drawing.Size(316, 26)
    $entry.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $dialog.Controls.Add($entry)

    $save = New-Object System.Windows.Forms.Button
    $save.Text = '新增'
    $save.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $save.Location = New-Object System.Drawing.Point(248, 54)
    $save.Size = New-Object System.Drawing.Size(80, 32)
    $dialog.Controls.Add($save)
    $dialog.AcceptButton = $save
    $dialog.CancelButton = $null
    $dialog.Add_Shown({ $entry.Focus() })

    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $taskText = $entry.Text.Trim()
        if (-not [string]::IsNullOrWhiteSpace($taskText)) {
            $script:tasks.Add([pscustomobject]@{ text = $taskText; done = $false })
            Save-Tasks
            Update-TaskList
        }
    }
    $dialog.Dispose()
}
$addButton.Add_Click({ Add-NewTask })

$script:contextMenu = New-Object System.Windows.Forms.ContextMenuStrip
$script:startupItem = New-Object System.Windows.Forms.ToolStripMenuItem('開機時自動啟動')
$script:startupItem.CheckOnClick = $true
$script:startupItem.Checked = Get-AutoStartEnabled
$script:startupItem.Add_Click({
    try {
        Set-AutoStart $script:startupItem.Checked
    }
    catch {
        $script:startupItem.Checked = -not $script:startupItem.Checked
        [System.Windows.Forms.MessageBox]::Show(
            "無法變更開機啟動設定：$($_.Exception.Message)",
            '設定失敗',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
})
$script:contextMenu.Items.Add($script:startupItem) | Out-Null

$script:contextMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
$exitItem = New-Object System.Windows.Forms.ToolStripMenuItem('結束小工具')
$exitItem.Add_Click({ $script:form.Close() })
$script:contextMenu.Items.Add($exitItem) | Out-Null

foreach ($control in @($script:form, $header, $title, $subtitle, $listPanel, $footer, $status, $resizeGrip)) {
    $control.ContextMenuStrip = $script:contextMenu
}
$addButton.ContextMenuStrip = $script:contextMenu
$listPanel.Add_SizeChanged({ Update-TaskList })

$script:dragStartCursor = $null
$script:dragStartLocation = $null
$script:resizeStartCursor = $null
$script:resizeStartSize = $null
$startDrag = {
    param($sender, $eventArgs)
    if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        $script:dragStartCursor = [System.Windows.Forms.Cursor]::Position
        $script:dragStartLocation = $script:form.Location
    }
}
$moveWidget = {
    param($sender, $eventArgs)
    if ($null -ne $script:dragStartCursor -and
        [System.Windows.Forms.Control]::MouseButtons -eq [System.Windows.Forms.MouseButtons]::Left) {
        $cursor = [System.Windows.Forms.Cursor]::Position
        $script:form.Location = New-Object System.Drawing.Point(
            ($script:dragStartLocation.X + $cursor.X - $script:dragStartCursor.X),
            ($script:dragStartLocation.Y + $cursor.Y - $script:dragStartCursor.Y)
        )
    }
}
$endDrag = {
    param($sender, $eventArgs)
    if ($null -ne $script:dragStartCursor) {
        $script:dragStartCursor = $null
        Save-Tasks
    }
}
foreach ($control in @($header, $title, $subtitle)) {
    $control.Add_MouseDown($startDrag)
    $control.Add_MouseMove($moveWidget)
    $control.Add_MouseUp($endDrag)
}

$resizeGrip.Add_MouseDown({
    param($sender, $eventArgs)
    if ($eventArgs.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        $script:resizeStartCursor = [System.Windows.Forms.Cursor]::Position
        $script:resizeStartSize = $script:form.Size
    }
})
$resizeGrip.Add_MouseMove({
    param($sender, $eventArgs)
    if ($null -ne $script:resizeStartCursor -and
        [System.Windows.Forms.Control]::MouseButtons -eq [System.Windows.Forms.MouseButtons]::Left) {
        $cursor = [System.Windows.Forms.Cursor]::Position
        $script:form.Size = New-Object System.Drawing.Size(
            ($script:resizeStartSize.Width + $cursor.X - $script:resizeStartCursor.X),
            ($script:resizeStartSize.Height + $cursor.Y - $script:resizeStartCursor.Y)
        )
    }
})
$resizeGrip.Add_MouseUp({
    param($sender, $eventArgs)
    if ($null -ne $script:resizeStartCursor) {
        $script:resizeStartCursor = $null
        Save-Tasks
    }
})

$script:weekTimer = New-Object System.Windows.Forms.Timer
$script:weekTimer.Interval = 15000
$script:weekTimer.Add_Tick({
    $monday = Get-MondayStart (Get-Date)
    if ($monday -gt $script:lastResetWeek) {
        foreach ($task in $script:tasks) {
            $task.done = $false
        }
        $script:lastResetWeek = $monday
        Save-Tasks
        Update-TaskList
    }
    if ([WeeklyTodoNative]::GetParentWindow($script:form.Handle) -ne $script:desktopParent) {
        $script:desktopParent = [WeeklyTodoNative]::AttachToDesktop($script:form.Handle)
        if ($script:desktopParent -ne [IntPtr]::Zero) {
            [WeeklyTodoNative]::Position(
                $script:form.Handle,
                $script:form.Left,
                $script:form.Top,
                $script:form.Width,
                $script:form.Height
            )
        }
    }
})

$script:form.Add_LocationChanged({
    if ($script:form.IsHandleCreated) {
        $script:widgetLocation = $script:form.Location
    }
})
$script:form.Add_Resize({
    if ($script:form.IsHandleCreated) {
        $script:widgetSize = $script:form.Size
    }
})
$script:form.Add_Shown({
    Update-TaskList
    $script:desktopParent = [WeeklyTodoNative]::AttachToDesktop($script:form.Handle)
    if ($script:desktopParent -eq [IntPtr]::Zero) {
        [System.Windows.Forms.MessageBox]::Show(
            '無法附著到 Windows 桌面底層。請確認桌面程序正常運作，或重新啟動小工具。',
            '桌面附著失敗',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
    else {
        [WeeklyTodoNative]::Position(
            $script:form.Handle,
            $script:form.Left,
            $script:form.Top,
            $script:form.Width,
            $script:form.Height
        )
    }
    $script:weekTimer.Start()
})
$script:form.Add_FormClosing({
    $script:weekTimer.Stop()
    Save-Tasks
})

$thisMonday = Get-MondayStart (Get-Date)
if ($null -eq $script:lastResetWeek) {
    $script:lastResetWeek = $thisMonday
}
elseif ($thisMonday -gt $script:lastResetWeek) {
    foreach ($task in $script:tasks) {
        $task.done = $false
    }
    $script:lastResetWeek = $thisMonday
}
Save-Tasks

[System.Windows.Forms.Application]::Run($script:form)

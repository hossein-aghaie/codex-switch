#Requires -Version 5.1
function Show-CasBackupWindow($Owner,[switch]$Setup) {
    Add-Type -AssemblyName System.Windows.Forms
    [xml]$layout=@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
 xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Codex Switch · پشتیبان‌گیری و بازیابی"
 Background="#10192B" Foreground="#F1F5FF" WindowStartupLocation="CenterOwner" Width="810"
 SizeToContent="Height" ResizeMode="NoResize" FlowDirection="RightToLeft" FontFamily="Segoe UI" FontSize="14">
 <Window.Resources>
  <Style TargetType="TextBlock"><Setter Property="TextWrapping" Value="Wrap"/><Setter Property="Margin" Value="0,5"/></Style>
  <Style TargetType="Button">
   <Setter Property="Padding" Value="12,10"/><Setter Property="Margin" Value="0,10,0,0"/>
   <Setter Property="Background" Value="#3964D8"/><Setter Property="Foreground" Value="White"/>
   <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
    <Border x:Name="Surface" CornerRadius="8" Padding="{TemplateBinding Padding}" Background="{TemplateBinding Background}">
     <ContentPresenter HorizontalAlignment="Center"/>
    </Border>
    <ControlTemplate.Triggers>
     <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Surface" Property="Background" Value="#4875ED"/></Trigger>
     <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Surface" Property="Opacity" Value="0.5"/></Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate></Setter.Value></Setter>
  </Style>
  <Style x:Key="Section" TargetType="TextBlock">
   <Setter Property="Foreground" Value="#9CB9FF"/><Setter Property="FontWeight" Value="SemiBold"/>
   <Setter Property="Margin" Value="2,6,2,4"/>
  </Style>
  <Style TargetType="RadioButton">
   <Setter Property="Foreground" Value="#F1F5FF"/><Setter Property="Cursor" Value="Hand"/>
   <Setter Property="Margin" Value="0,0,0,5"/>
   <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RadioButton">
    <Border x:Name="Card" Background="#172339" BorderBrush="#2C3E5B" BorderThickness="1" CornerRadius="9" Padding="11,8">
     <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="22"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <Grid Width="14" Height="14" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="0,4,0,0">
       <Ellipse Stroke="#99B0D1" StrokeThickness="1.5"/><Ellipse x:Name="Dot" Fill="#92B4FF" Margin="3" Visibility="Hidden"/>
      </Grid>
      <StackPanel Grid.Column="1">
       <TextBlock Text="{TemplateBinding Content}" FontWeight="SemiBold" Margin="0"/>
       <TextBlock Text="{Binding Path=(AutomationProperties.HelpText), RelativeSource={RelativeSource TemplatedParent}}" TextWrapping="Wrap" Foreground="#C0CFE6" FontSize="12" Margin="0,3,0,0"/>
      </StackPanel>
     </Grid>
    </Border>
    <ControlTemplate.Triggers>
     <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Card" Property="Background" Value="#213351"/></Trigger>
     <Trigger Property="IsChecked" Value="True"><Setter TargetName="Card" Property="BorderBrush" Value="#82A7FF"/><Setter TargetName="Card" Property="Background" Value="#213967"/><Setter TargetName="Dot" Property="Visibility" Value="Visible"/></Trigger>
     <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Card" Property="Opacity" Value="0.55"/></Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate></Setter.Value></Setter>
  </Style>
  <Style TargetType="PasswordBox"><Setter Property="Padding" Value="6"/><Setter Property="FlowDirection" Value="LeftToRight"/></Style>
 </Window.Resources>
 <ScrollViewer VerticalScrollBarVisibility="Auto">
 <Grid Margin="18,12,18,16">
  <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="16"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
  <StackPanel x:Name="Mode">
   <TextBlock Style="{StaticResource Section}" Text="حساب‌ها"/>
   <RadioButton Tag="3" Content="پشتیبان خودکار حساب‌ها" IsChecked="True"
     AutomationProperties.HelpText="با افزودن حساب، ورود مجدد یا تغییر نشست به‌روز می‌شود."/>
   <RadioButton Tag="4" Content="بازیابی حساب‌ها"
     AutomationProperties.HelpText="بعد از نصب ویندوز، حساب‌ها را به فهرست خالی برگردان."/>
   <TextBlock Style="{StaticResource Section}" Text="چت‌ها و پیوست‌ها"/>
   <RadioButton Tag="0" Content="ساخت پشتیبان از چت‌ها"
     AutomationProperties.HelpText="چت‌ها و تصاویر را ذخیره کن. افزودن حساب‌ها اختیاری است."/>
   <RadioButton Tag="2" Content="بازیابی چت‌ها"
     AutomationProperties.HelpText="چت‌ها را در ویندوز جدید یا درایو دیگری برگردان."/>
   <TextBlock Style="{StaticResource Section}" Text="مشترک برای هر دو نوع پشتیبان"/>
   <RadioButton Tag="1" Content="بررسی رمز و سلامت فایل"
     AutomationProperties.HelpText="بدون بازیابی اطلاعات، رمز و سلامت فایل را بررسی کن."/>
  </StackPanel>
  <Border Grid.Column="2" Background="#162238" CornerRadius="12" Padding="16" Margin="0,6,0,5">
  <StackPanel>
  <TextBlock x:Name="Heading" FontWeight="SemiBold" FontSize="18"/>
  <TextBlock x:Name="AutoState" Foreground="#FFD19B" FontSize="13"/>
  <ComboBox x:Name="DestinationMode" SelectedIndex="0" Visibility="Collapsed" Padding="8" Margin="0,6" AutomationProperties.Name="مقصد بازیابی چت‌ها">
   <ComboBoxItem Content="مسیر پیش‌فرض کدکس"/>
   <ComboBoxItem Content="مسیر دلخواه در این رایانه"/>
  </ComboBox>
  <StackPanel x:Name="HomePanel">
   <TextBlock x:Name="PathLabel" Foreground="#ABBFDC" FontSize="12" Margin="0,4,0,1"/>
   <TextBlock x:Name="Source" FlowDirection="LeftToRight" FontSize="12" Margin="0,0,0,4" TextWrapping="Wrap"/>
  </StackPanel>
  <TextBlock x:Name="Hint" Foreground="#CAD8EE"/>
  <CheckBox x:Name="Include" Foreground="White" Margin="0,8" Content="حساب‌های ذخیره‌شده را هم همراه چت‌ها منتقل کن" IsChecked="True"/>
  <TextBlock x:Name="PasswordLabel" Text="رمز پشتیبان"/>
  <PasswordBox x:Name="Secret"/>
  <StackPanel x:Name="ConfirmPanel">
   <TextBlock Text="تکرار رمز پشتیبان"/>
   <PasswordBox x:Name="Repeat"/>
  </StackPanel>
  <Button x:Name="Run" Content="انتخاب محل ذخیره" IsDefault="True"/>
  <ProgressBar x:Name="Progress" Height="4" Margin="0,10" IsIndeterminate="True" Visibility="Collapsed"/>
  <TextBlock x:Name="Feedback" Foreground="#FFD19B" MaxWidth="494"/>
  <TextBox x:Name="ResultPath" FlowDirection="LeftToRight" IsReadOnly="True" Visibility="Collapsed" TextWrapping="Wrap" Padding="6"/>
  <Button x:Name="Activate" Visibility="Collapsed" Content="فعال‌کردن مسیر جدید برای ورود بعدی"/>
  </StackPanel>
  </Border>
 </Grid>
 </ScrollViewer>
</Window>
'@
    $dlg=[Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($layout))
    $dlg.Owner=$Owner
    $dlg.MaxHeight=[Windows.SystemParameters]::WorkArea.Height-35
    $w=@{Working=$false}
    foreach ($id in 'Source','Mode','Hint','Include','Secret','Repeat','ConfirmPanel','Run','Progress','Feedback','ResultPath','Activate') { $w[$id]=$dlg.FindName($id) }
    foreach ($id in 'AutoState','PasswordLabel','Heading','HomePanel') { $w[$id]=$dlg.FindName($id) }
    $w.PathLabel=$dlg.FindName('PathLabel')
    $w.DestinationMode=$dlg.FindName('DestinationMode')
    $refreshDestination={
        if ($w.DestinationMode.SelectedIndex -eq 0) {
            $w.PathLabel.Text='مقصد بازیابی چت‌ها'
            $w.Source.Text=Get-CasChatDestination
            $w.Hint.Text='کدکس را ببند. اگر مقصد از قبل چت داشته باشد، بازیابی متوقف می‌شود.'
            $w.Run.Content='انتخاب فایل و تأیید مسیر پیش‌فرض'
        } else {
            $w.PathLabel.Text='نمونهٔ مقصد در صورت انتخاب درایو دی'
            $w.Source.Text='D:\CodexData'
            $w.Hint.Text='کدکس را ببند. بعد از انتخاب فایل، پوشهٔ والد را انتخاب کن. مسیر نهایی قبل از بازیابی نمایش داده می‌شود.'
            $w.Run.Content='انتخاب فایل و مسیر دلخواه'
        }
    }
    $w.DestinationMode.Add_SelectionChanged($refreshDestination)
    $w.Saved=$false
    try { $w.Saved=[bool](Get-CasRecovery) } catch { }
    $choices=@($w.Mode.Children | Where-Object { $_ -is [Windows.Controls.RadioButton] })
    $update={
        $choice=$choices | Where-Object { $_.IsChecked }
        $m=$w.Action=[int]$choice.Tag
        $w.Heading.Text=$choice.Content
        $w.HomePanel.Visibility=if ($m -eq 1 -or ($m -eq 3 -and $w.Saved)) { 'Collapsed' } else { 'Visible' }
        $w.PathLabel.Text=@('پوشهٔ چت‌ها · محل ذخیره را خودت انتخاب می‌کنی','','نمونهٔ مقصد در صورت انتخاب درایو دی','محل ذخیره در یک زیرپوشهٔ اختصاصی','مقصد حساب‌ها در این ویندوز')[$m]
        $w.Source.Text=switch ($m) {
            3 { Join-Path $script:CasDataRoot 'Backups' }
            4 { $script:CasVault }
            2 { 'D:\CodexData' }
            default { $script:CasHome }
        }
        $w.AutoState.Visibility=if ($m -in 3,4) { 'Visible' } else { 'Collapsed' }
        $w.AutoState.Text=if ($w.Saved) { 'پشتیبان خودکار حساب‌ها روشن است.' } else { 'پشتیبان خودکار حساب‌ها خاموش است.' }
        $w.AutoState.Foreground=if ($w.Saved) { '#81D9B3' } else { '#FFD19B' }
        $w.Hint.Text=@(
            'کدکس را ببند. رمزی با حداقل ۵ نویسه تعیین کن و فایل را روی درایو دیگری ذخیره کن.',
            'قبل از پاک‌کردن ویندوز، فایل پشتیبان حساب‌ها یا چت‌ها را انتخاب کن تا مطمئن شوی رمز درست است و فایل آسیب ندیده است.',
            'کدکس را ببند. پس از انتخاب فایل، پوشهٔ والد را انتخاب کن. پوشهٔ تازه‌ای به نام CodexData در آن ساخته می‌شود.',
            'رمزی با حداقل ۵ نویسه تعیین کن و برای ویندوز جدید نگه دار. بعد از ذخیره، مسیر دقیق فایل نمایش داده می‌شود.',
            'فایل accounts.casbackup را از زیرپوشهٔ Backups در Data انتخاب کن. فهرست حساب‌ها باید خالی باشد. نشست فعال و چت‌ها تغییر نمی‌کنند.'
        )[$m]
        if ($m -eq 0 -and $w.Saved) { $w.Hint.Text='کدکس را ببند. فایل با رمز ذخیره‌شده ساخته می‌شود. آن را روی درایو دیگری ذخیره کن.' }
        $w.Run.Content=@('انتخاب محل ذخیره','انتخاب فایل و بررسی','انتخاب فایل و مقصد','ذخیرهٔ رمز و ساخت پشتیبان حساب‌ها','انتخاب فایل حساب‌ها')[$m]
        $w.PasswordLabel.Text=if ($w.Saved -and $m -ne 3) { 'برای استفاده از رمز ذخیره‌شده، این کادر را خالی بگذار.' } else { 'رمز بازیابی' }
        $w.PasswordLabel.Visibility=$w.Secret.Visibility=if ($m -eq 0 -and $w.Saved) { 'Collapsed' } else { 'Visible' }
        $w.ConfirmPanel.Visibility=if ($m -eq 3 -or ($m -eq 0 -and !$w.Saved)) { 'Visible' } else { 'Collapsed' }
        $w.Include.Visibility=if ($m -in 0,2) { 'Visible' } else { 'Collapsed' }
        $w.DestinationMode.Visibility=if ($m -eq 2) { 'Visible' } else { 'Collapsed' }
        $w.Include.Content='حساب‌های ذخیره‌شده را هم همراه چت‌ها منتقل کن'
        $w.Include.IsEnabled=$true
        if ($m -eq 2) {
            & $refreshDestination
            if (@(Get-CasSlotNumbers).Count) {
                $w.Include.Visibility='Collapsed'
                $w.AutoState.Visibility='Visible'
                $w.AutoState.Foreground='#81D9B3'
                $w.AutoState.Text='حساب‌های فعلی حفظ می‌شوند. فقط چت‌ها و پیوست‌ها برمی‌گردند.'
            }
        }
        $w.Feedback.Text=''
        $w.ResultPath.Visibility='Collapsed'
        $w.Activate.Visibility='Collapsed'
        if ($w.Saved -and $m -eq 3) {
            $w.Hint.Text='برای ادامهٔ پشتیبان‌گیری کاری لازم نیست. فقط برای تغییر رمز، کادرها را پر کن. فایل‌های قبلی با رمز قبلی باز می‌شوند.'
            $w.Run.Content='تغییر رمز و ساخت پشتیبان تازه'
            $w.ResultPath.Text=Join-Path $script:CasDataRoot ('Backups\'+(Get-CasRecovery).Id+'\accounts.casbackup')
            $w.ResultPath.Visibility='Visible'
        }
        $w.Secret.Clear()
        $w.Repeat.Clear()
    }
    & $update
    foreach ($choiceButton in $choices) { $choiceButton.Add_Checked($update) }
    $dlg.Add_Closing({ param($sender,$eventArgs) $eventArgs.Cancel=$w.Working })
    $w.Activate.Add_Click({
        $newPath=$w.ResultPath.Text
        $question="مسیر داده‌های کدکس برای این کاربر ویندوز تغییر کند؟ فایل‌های مسیر قبلی در جای خود می‌مانند. پس از تأیید، برنامه را ببند و از ویندوز خارج و دوباره وارد شو.`n"+$newPath
        if ([Windows.MessageBox]::Show($dlg,$question,'CODEX_HOME','YesNo','Question','No') -ne 'Yes') { return }
        try {
            [Environment]::SetEnvironmentVariable('CODEX_HOME',$newPath,'User')
            $w.Feedback.Text='مسیر ذخیره شد. پیش از سوییچ از ویندوز خارج شو و دوباره وارد شو. سپس سوییچر را باز کن و حساب موردنظر را انتخاب کن.'
            $w.Activate.Visibility='Collapsed'
        } catch { $w.Feedback.Text='تغییر مسیر انجام نشد. مسیر بالا را برای متغیر کاربری CODEX_HOME تنظیم کن.' }
    })
    $w.Run.Add_Click({
        $m=$w.Action
        $pwdText=$w.Secret.Password
        if (!$pwdText -and $w.Saved -and $m -ne 3) {
            try { $pwdText=(Get-CasRecovery).Password } catch { $w.Feedback.Text='رمز ذخیره‌شده قابل خواندن نیست.'; return }
        }
        $w.Feedback.Foreground='#FFD19B'
        $w.Activate.Visibility='Collapsed'
        $w.ResultPath.Visibility='Collapsed'
        if ($pwdText.Length -lt 5) { $w.Feedback.Text='رمز پشتیبان باید حداقل ۵ نویسه باشد.'; return }
        if ($w.ConfirmPanel.Visibility -eq 'Visible' -and ![string]::Equals($pwdText,$w.Repeat.Password,[StringComparison]::Ordinal)) { $w.Feedback.Text='تکرار رمز یکسان نیست.'; return }
        $chatsOnly=!$w.Include.IsChecked
        $w.Working=$true
        try {
            if ($m -in 0,2) { Assert-CasOffline }
            if ($m -eq 3) {
                $w.Run.IsEnabled=$false
                $w.Mode.IsEnabled=$false
                $w.Progress.Visibility='Visible'
                & $script:CasPump
                $null=Update-CasAccountBackup -NewPassword $pwdText
                $w.Saved=$true
                & $update
                $w.Feedback.Text='پشتیبان حساب‌ها ساخته شد. پنجره را ببند و سوییچ را ادامه بده.'
                $w.Feedback.Foreground='#81D9B3'
                return
            }
            if ($m -eq 0) {
                $picker=[Microsoft.Win32.SaveFileDialog]::new()
                $picker.FileName='Codex-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.casbackup'
                $picker.OverwritePrompt=$false
            } else { $picker=[Microsoft.Win32.OpenFileDialog]::new() }
            $picker.Filter='Codex Switch (*.casbackup)|*.casbackup'
            if ($m -eq 4) { $picker.InitialDirectory=Join-Path $script:CasDataRoot 'Backups' }
            if (!$picker.ShowDialog($dlg)) { return }
            $selected=$picker.FileName
            if ($m -eq 2 -and $w.DestinationMode.SelectedIndex -eq 1) {
                $folder=[Windows.Forms.FolderBrowserDialog]::new()
                try {
                    $folder.Description='پوشهٔ والد را انتخاب کن. چت‌ها در زیرپوشهٔ CodexData بازیابی می‌شوند.'
                    if ($folder.ShowDialog() -ne 'OK') { return }
                    $destination=Get-CasChatDestination $folder.SelectedPath
                } finally { $folder.Dispose() }
            } elseif ($m -eq 2) { $destination=Get-CasChatDestination }
            if ($m -eq 2) {
                $confirm="چت‌ها در این مسیر بازیابی شوند؟`n"+$destination
                if ([Windows.MessageBox]::Show($dlg,$confirm,'Codex Switch','YesNo','Question','No') -ne 'Yes') { return }
            }
            foreach ($id in 'Run','Secret','Repeat','Mode','Include','DestinationMode') { $w[$id].IsEnabled=$false }
            $w.Progress.Visibility='Visible'
            $w.Feedback.Text='در حال پردازش فایل‌ها…'
            & $script:CasPump
            $watch=[Diagnostics.Stopwatch]::StartNew()
            $pulse={ if ($watch.ElapsedMilliseconds -gt 150) { & $script:CasPump; $watch.Restart() } }
            Initialize-CasArchive
            if ($m -eq 4) {
                $count=Restore-CasAccountBackup $selected $pwdText
                $w.Saved=$true
                & $update
                $w.Feedback.Text="تعداد حساب‌های بازیابی‌شده $count است. پنجره را ببند و حساب دلخواه را انتخاب کن."
            } elseif ($m -eq 1) {
                [CasArchive]::Read($selected,$pwdText,$null,$pulse)
                $w.Feedback.Text='رمز درست است و فایل از زمان ساخت تغییر نکرده است.'
            } else {
                if ($m -eq 0) {
                    $stats=New-CasPortableBackup $selected $pwdText -ChatsOnly:$chatsOnly -Pulse $pulse
                    $w.ResultPath.Text=$selected
                    $title='پشتیبان ساخته و بررسی شد.'
                } else {
                    $stats=Restore-CasPortableBackup $selected $pwdText $destination -ChatsOnly:$chatsOnly -Pulse $pulse
                    $w.ResultPath.Text=$stats.Home
                    if ($stats.Home -ine $script:CasHome) {
                        $w.Activate.Visibility='Visible'
                        $title='بازیابی انجام شد. مسیر فعال هنوز تغییر نکرده است.'
                    } else { $title='چت‌ها در مسیر فعال کدکس بازیابی شدند.' }
                    if ($stats.Accounts) { $w.Saved=$true }
                    if ($stats.Preserved -or $stats.Accounts) { $w.Include.Visibility='Collapsed' }
                }
                $summary=if ($m -eq 2 -and $stats.Preserved) { ' حساب‌های فعلی حفظ شدند.' } else { ' تعداد حساب‌ها '+$stats.Accounts }
                $w.Feedback.Text=$title+$summary+' تعداد فایل‌های تاریخچه و پیوست‌ها '+$stats.Files
                $w.ResultPath.Visibility='Visible'
            }
            $w.Feedback.Foreground='#81D9B3'
        } catch {
            $w.Feedback.Text=switch -Regex ($_.Exception.ToString()) {
                'CAS_OCCUPIED' { 'برای محافظت از حساب‌های فعلی، بازیابی فقط در فهرست خالی و بدون سوییچ نیمه‌تمام انجام می‌شود.'; break }
                'CAS_NOT_ACCOUNTS' { 'برای این فایل از گزینهٔ بازیابی در پوشهٔ تازه استفاده کن.'; break }
                'CAS_IMPORTED' { 'حساب‌ها برگشتند. برای فعال کردن پشتیبان خودکار رمز بازیابی را تنظیم کن.'; break }
                'CAS_BAD_MAC|InvalidDataException(?!: CAS_DB)' { 'رمز نادرست است یا فایل پشتیبان آسیب دیده است.'; break }
                'CAS_OPEN' { 'ابتدا کدکس، پنجره‌های چت‌جی‌پی‌تی و ابزار خط فرمان کدکس را کامل ببند.'; break }
                'CAS_PENDING' { 'اول وضعیت سوییچ نیمه‌تمام را مشخص کن.'; break }
                'CAS_HISTORY' { 'مقصد از قبل اطلاعات چت دارد. برای حفظ آن‌ها، مسیر دلخواه دیگری انتخاب کن.'; break }
                'CAS_EXISTS' { 'مسیر در دسترس نیست یا فایل هم‌نام وجود دارد. مسیر دیگری انتخاب کن.'; break }
                'CAS_LOCATION' { 'مسیر محلی و مستقیم، خارج از پوشهٔ برنامه و داده‌های فعلی انتخاب کن.'; break }
                'CAS_CHANGED' { 'هنگام کپی داده‌ها تغییر کردند. برنامه‌های مرتبط را ببند و دوباره تلاش کن.'; break }
                'CAS_EMPTY' { 'داده‌ای برای انتقال پیدا نشد.'; break }
                'CAS_DB' { 'ساختار فهرست چت‌ها سازگار نیست. مسیر فعال تغییر نکرد.'; break }
                'CAS_PARTIAL' { 'فایل‌های چت بازیابی شدند، اما انتقال حساب‌ها کامل نشد. مسیر فعال تغییر نکرد.'; break }
                default { 'عملیات کامل نشد. فضای آزاد، دسترسی به مسیر و خوانایی فایل‌ها را بررسی کن. ممکن است فایل موقت باقی مانده باشد.' }
            }
        } finally {
            $w.Working=$false
            $w.Progress.Visibility='Collapsed'
            foreach ($id in 'Run','Secret','Repeat','Mode','Include','DestinationMode') { $w[$id].IsEnabled=$true }
            $w.Secret.Clear()
            $w.Repeat.Clear()
            $pwdText=$null
        }
    })
    $null=$dlg.ShowDialog()
}

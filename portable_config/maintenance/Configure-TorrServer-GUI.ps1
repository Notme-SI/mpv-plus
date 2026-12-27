param([Parameter(Mandatory=$true)][string]$ConfigPath,[ValidateSet('ru','en')][string]$Language='ru')
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Configure-TorrServer.ps1') -Library
Add-Type -AssemblyName System.Windows.Forms
$form=New-Object Windows.Forms.Form
$form.Text=if($Language -eq 'en'){'Torrent server'}else{'Торрент-сервер'}; $form.StartPosition='CenterScreen'
$form.Font=[Drawing.Font]::new('Segoe UI',10)
$form.AutoScaleMode='Font'
$form.ClientSize=[Drawing.Size]::new(496,334)
$form.FormBorderStyle='FixedDialog'; $form.MaximizeBox=$false
$form.BackColor=[Drawing.ColorTranslator]::FromHtml('#141414')
$form.ForeColor=[Drawing.Color]::White
$heading=New-Object Windows.Forms.Label
$heading.Text=$form.Text; $form.Text='mpv+ — '+$form.Text; $heading.Font=[Drawing.Font]::new('Segoe UI Semibold',18)
$heading.SetBounds(17,12,446,38); $form.Controls.Add($heading)
$hint=New-Object Windows.Forms.Label
$hint.Text=if($Language -eq 'en'){'Use the same URL and port as in Lampa. No path or login.'}else{'Адрес и порт как в Lampa. Без пути, логина и пароля.'}
$hint.ForeColor=[Drawing.ColorTranslator]::FromHtml('#BCBCBC')
$hint.SetBounds(20,49,448,30); $form.Controls.Add($hint)
$labels=if($Language -eq 'en'){@('Server URL','Login','Password','Save','Saved. Restart the player.')}else{@('Адрес сервера','Логин','Пароль','Сохранить','Сохранено. Перезапустите плеер.')}
$inputs=@()
foreach($row in @(@($labels[0],87),@($labels[1],133),@($labels[2],179))) {
    $label=New-Object Windows.Forms.Label; $label.Text=$row[0]; $label.SetBounds(20,($row[1]+2),120,27)
    $box=New-Object Windows.Forms.TextBox; $box.SetBounds(151,$row[1],322,28)
    $box.BackColor=[Drawing.ColorTranslator]::FromHtml('#292929'); $box.ForeColor=[Drawing.Color]::White
    $box.BorderStyle='FixedSingle'
    $box.Add_Enter({$this.BackColor=[Drawing.Color]::FromArgb(65,65,65)})
    $box.Add_Leave({$this.BackColor=[Drawing.Color]::FromArgb(41,41,41)})
    if($row[0] -eq $labels[2]) {$box.UseSystemPasswordChar=$true}
    $form.Controls.Add($label); $form.Controls.Add($box); $inputs+=,$box
}
if(Test-Path -LiteralPath $ConfigPath) {
    $values=@{}; Get-Content -LiteralPath $ConfigPath -Encoding UTF8 | ForEach-Object {if($_ -match '^([^#=]+)=(.*)$') {$values[$Matches[1].Trim()]=$Matches[2].Trim()}}
    try {
        $uri=[Uri]($values.scheme+'://'+$values.host+':'+$values.port)
        $inputs[0].Text=$uri.GetLeftPart([UriPartial]::Authority) -replace '//[^/@]+@','//'
        $parts=$uri.UserInfo -split ':',2
        if($parts.Count -gt 0){$inputs[1].Text=[Uri]::UnescapeDataString($parts[0])}
        if($parts.Count -gt 1){$inputs[2].Text=[Uri]::UnescapeDataString($parts[1])}
    } catch {}
}
$save=New-Object Windows.Forms.Button; $save.Text=$labels[3]; $save.SetBounds(336,272,137,40)
$save.FlatStyle='Flat'; $save.FlatAppearance.BorderSize=0
$save.ForeColor=$form.BackColor; $save.BackColor=[Drawing.ColorTranslator]::FromHtml('#E6E6E6')
$cancel=New-Object Windows.Forms.Button
$cancel.Text=if($Language -eq 'en'){'Cancel'}else{'Отмена'}
$cancel.SetBounds(212,272,112,40); $cancel.FlatStyle='Flat'
$cancel.DialogResult='Cancel'; $form.CancelButton=$cancel; $form.Controls.Add($cancel)
$cancel.BackColor=[Drawing.Color]::FromArgb(49,49,49);$cancel.FlatAppearance.BorderSize=0
$cancel.FlatAppearance.MouseOverBackColor=[Drawing.Color]::FromArgb(72,72,72)
$save.FlatAppearance.MouseOverBackColor=[Drawing.Color]::White
foreach($button in @($cancel,$save)){$button.Cursor=[Windows.Forms.Cursors]::Hand}
$feedback=New-Object Windows.Forms.Label
$feedback.SetBounds(20,217,454,50);$feedback.ForeColor=[Drawing.Color]::Gainsboro
$form.Controls.Add($feedback)
try {
    Add-Type -Namespace Player -Name TitleBar -MemberDefinition '[System.Runtime.InteropServices.DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h,int attribute,ref int value,int size);'
    $dark=1
    if([Player.TitleBar]::DwmSetWindowAttribute($form.Handle,20,[ref]$dark,4) -ne 0){[void][Player.TitleBar]::DwmSetWindowAttribute($form.Handle,19,[ref]$dark,4)}
    $form.Icon=[Drawing.Icon]::new((Join-Path $PSScriptRoot '../assets/mpv-monochrome.ico'))
} catch {}
$save.Add_Click({
    try {
        $content=Get-TorrServerConfig $inputs[0].Text $inputs[1].Text $inputs[2].Text
        [IO.Directory]::CreateDirectory((Split-Path -Parent $ConfigPath))|Out-Null
        [IO.File]::WriteAllText($ConfigPath,$content,[Text.UTF8Encoding]::new($false))
        $feedback.Text=$labels[4]
        $cancel.Text=if($Language -eq 'en'){'Close'}else{'Закрыть'}
        $cancel.Focus()
    } catch {$feedback.Text=if($_.Exception -is [IO.IOException] -or $_.Exception -is [UnauthorizedAccessException]){if($Language -eq 'en'){'Cannot save. Check write permissions.'}else{'Нет доступа к файлу настроек. Проверьте права на запись.'}}elseif($Language -eq 'en'){'Use http:// or https:// with a host and port. Enter credentials separately.'}else{'Укажите адрес с http:// или https:// и порт без пути. Логин и пароль вводятся отдельно.'}}
})
$form.Controls.Add($save);$form.AcceptButton=$save
[void]$form.ShowDialog()

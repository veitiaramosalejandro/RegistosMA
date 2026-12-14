# Exact application translations. Format arguments are inserted after translation so that
# paths, names and other user values are never translated.
function Get-LocalizedUiText {
    param([AllowEmptyString()][string]$Text, [object[]]$Values = @())
    if (-not $script:UiTextCatalog) {
        $script:UiTextCatalog = @{}
        $path = Join-Path $PSScriptRoot 'Ui_Texts.json'
        foreach ($entry in ([IO.File]::ReadAllText($path, [Text.Encoding]::UTF8) | ConvertFrom-Json)) {
            $script:UiTextCatalog[$entry.source] = $entry
        }
    }
    $entry = $script:UiTextCatalog[$Text]
    if ($entry) {
        if ($script:UiLanguage -eq 'en') { $Text = $entry.en } else { $Text = $entry.pt }
    }
    if ($Values.Count) { return [string]::Format([Globalization.CultureInfo]::CurrentCulture, $Text, $Values) }
    return $Text
}

# Translate known application errors while leaving external/system diagnostics intact.
function Get-LocalizedUiMessage {
    param([AllowEmptyString()][string]$Text)
    $translated = Get-LocalizedUiText $Text
    if ($translated -ne $Text -or $script:UiTextCatalog.ContainsKey($Text)) { return $translated }
    foreach ($entry in $script:UiTextCatalog.Values) {
        if ($entry.source -notmatch '\{\d+\}') { continue }
        $pattern = '^' + [regex]::Escape($entry.source) + '$'
        $pattern = [regex]::Replace($pattern, '\\\{\d+}', '(.*?)')
        $match = [regex]::Match($Text, $pattern)
        if ($match.Success) {
            $values = @($match.Groups | Select-Object -Skip 1 | ForEach-Object {$_.Value})
            return Get-LocalizedUiText $entry.source -Values $values
        }
    }
    return $Text
}

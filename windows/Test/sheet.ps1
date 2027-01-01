param([int]$from)
$text = Get-Content -Raw sheet/all.txt
for ($i = $from; $i -lt $from + 10; $i++) { if ($text.Length -gt $i * 4000) { "::notice title=sheet $i::" + $text.Substring($i * 4000, [Math]::Min(4000, $text.Length - $i * 4000)) } }
"$($text.Length) in all"

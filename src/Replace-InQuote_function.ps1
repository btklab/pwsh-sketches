<#
.SYNOPSIS
    Replace-InQuote (Alias: qsed) - Replace substrings enclosed in double quotes.

    default: Replace spaces with underscores only within strings
             enclosed in double quotes.

    PS> echo 'aaa "b b b" ccc' | Replace-InQuote -From " " -To "_"

        aaa "b_b_b" ccc


    Function behavior:

    Note that this function allows you to specify arbitrary types
    and numbers of enclosing characters using -Quote or -PunctuationMarks,
    but it does not differentiate between the types of enclosing characters.
    This function reads the input line by line, from left to right,
    character by character, treating the odd-numbered enclosing characters
    found as opening brackets and the even-numbered enclosing characters
    found as closing brackets.

.NOTES
    about_Regular_Expressions - PowerShell
    https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_regular_expressions

    Regular Expression Language - Quick Reference - .NET
    https://learn.microsoft.com/en-us/dotnet/standard/base-types/regular-expression-language-quick-reference

.LINK
    csv2txt, csv2sqlite,
    Process-CsvColumn (csv2proc),
    Replace-InQuote (qsed),
    Process-InQuote (qproc)


.EXAMPLE
    # Read from standard input and transform
    $logEntries = @(
        '192.168.1.1 - - [25/Mar/2025:06:45:00 +0900] "GET /index.html HTTP/1.1" 200 1234',
        '203.0.113.12 - - [25/Mar/2025:06:45:02 +0900] "POST /api/data HTTP/1.1" 500 432',
        '198.51.100.42 - - [25/Mar/2025:06:45:04 +0900] "PUT /upload HTTP/1.1" 201 5678'
    )

    # Replace spaces with underscores only within strings enclosed in double quotes.
    $logEntries | Replace-InQuote -From ' ' -To '_'

    192.168.1.1 - - [25/Mar/2025:06:45:00 +0900] "GET_/index.html_HTTP/1.1" 200 1234
    203.0.113.12 - - [25/Mar/2025:06:45:02 +0900] "POST_/api/data_HTTP/1.1" 500 432
    198.51.100.42 - - [25/Mar/2025:06:45:04 +0900] "PUT_/upload_HTTP/1.1" 201 5678

    # Format Apache log into space-delimited data.
    $logEntries | Replace-InQuote -From " " -To "_" -PunctuationMarks '[', ']'

    192.168.1.1 - - [25/Mar/2025:06:45:00_+0900] "GET_/index.html_HTTP/1.1" 200 1234
    203.0.113.12 - - [25/Mar/2025:06:45:02_+0900] "POST_/api/data_HTTP/1.1" 500 432
    198.51.100.42 - - [25/Mar/2025:06:45:04_+0900] "PUT_/upload_HTTP/1.1" 201 5678

    # First match only
    $logEntries | Replace-InQuote -From " " -To "_" -FirstMatch

    192.168.1.1 - - [25/Mar/2025:06:45:00 +0900] "GET_/index.html HTTP/1.1" 200 1234
    203.0.113.12 - - [25/Mar/2025:06:45:02 +0900] "POST_/api/data HTTP/1.1" 500 432
    198.51.100.42 - - [25/Mar/2025:06:45:04 +0900] "PUT_/upload HTTP/1.1" 201 5678


.EXAMPLE
    # Convert to object
    $logEntries `
        | Replace-InQuote -From " " -To "_" -PunctuationMarks '[', ']' `
        | ConvertFrom-Csv -Delimiter " " -Header (1..7 | ForEach-Object { "c$_" }) `
        | Format-Table

    c1            c2 c3 c4                           c5                       c6  c7
    --            -- -- --                           --                       --  --
    192.168.1.1   -  -  [25/Mar/2025:06:45:00_+0900] GET_/index.html_HTTP/1.1 200 1234
    203.0.113.12  -  -  [25/Mar/2025:06:45:02_+0900] POST_/api/data_HTTP/1.1  500 432
    198.51.100.42 -  -  [25/Mar/2025:06:45:04_+0900] PUT_/upload_HTTP/1.1     201 5678

    # Replace underscores with spaces in the strings
    # of columns c4 and c5 using Replace-ForEach function
    $logEntries `
        | Replace-InQuote -From " " -To "_" -PunctuationMarks '[', ']' `
        | ConvertFrom-Csv -Delimiter " " -Header (1..7 | ForEach-Object { "c$_" }) `
        | Replace-ForEach -Property c4, c5 -From "_" -To " " `
        | Format-Table

    c1            c2 c3 c4                           c5                       c6  c7
    --            -- -- --                           --                       --  --
    192.168.1.1   -  -  [25/Mar/2025:06:45:00 +0900] GET /index.html HTTP/1.1 200 1234
    203.0.113.12  -  -  [25/Mar/2025:06:45:02 +0900] POST /api/data HTTP/1.1  500 432
    198.51.100.42 -  -  [25/Mar/2025:06:45:04 +0900] PUT /upload HTTP/1.1     201 5678
#>
function Replace-InQuote {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false, Position = 0)]
        [Alias('f')]
        [string] $From = " ",

        [Parameter(Mandatory = $false, Position = 1)]
        [Alias('t')]
        [string] $To = '_',

        [Parameter(Mandatory = $false)]
        [switch] $SkipBlank,

        [Parameter(Mandatory = $false)]
        [switch] $SimpleMatch,

        [Parameter(Mandatory = $false)]
        [switch] $FirstMatch,

        [Parameter(Mandatory = $false)]
        [int] $FirstMatchCount = 1,

        [Parameter(Mandatory = $false)]
        [switch] $CaseSensitive,

        [Parameter(Mandatory = $false)]
        [Alias('q')]
        [string] $Quote = '"',

        [Parameter(Mandatory = $false)]
        [Alias('p')]
        [string[]] $PunctuationMarks,

        [Parameter(Mandatory = $false, ValueFromPipeline = $true)]
        [string[]] $TextObject
    )
    begin {
        # Begin block: Initialization process
        function isPuncMark {
            param (
                [Parameter(Mandatory = $false)]
                [string] $c
            )
            [bool] $quoteFlag = $false
            if ($Quote -ne '') {
                if ($c -eq $Quote) {
                    $quoteFlag = $true
                }
            }
            if ($PunctuationMarks.Count -gt 0) {
                if ($c -in $PunctuationMarks) {
                    $quoteFlag = $true
                }
            }
            return $quoteFlag
        }
        [regex] $regex = $From
    }
    process {
        # Process block: Input data processing
        [string] $line = $_
        if ($line -eq '') {
            if (-not $SkipBlank) {
                Write-Output ''
            }
            return
        }
        [string[]] $lineAry = $line.ToCharArray()
        # Process each line
        [bool] $inQuote = $false
        [string] $currentQuote = ''
        [string] $writeLine = ''
        for ($i = 0; $i -lt $lineAry.Count; $i++) {
            [string] $char = $lineAry[$i]
            Write-Debug "$char $(isPuncMark $char)"
            if (isPuncMark $char) {
                if ($inQuote) {
                    # End of quote
                    $inQuote = $false
                    if ($FirstMatch) {
                        [string] $replaced = $regex.Replace($currentQuote, $To, $FirstMatchCount)
                    } elseif ($SimpleMatch) {
                        [string] $replaced = $currentQuote.Replace($From, $To)
                    } elseif ($CaseSensitive) {
                        [string] $replaced = $currentQuote -creplace $regex, $To
                    } else {
                        [string] $replaced = $currentQuote -replace $regex, $To
                    }
                    $writeLine += $replaced
                    $currentQuote = ''
                    $writeLine += $char
                } else {
                    # Start of quote
                    $inQuote = $true
                    $writeLine += $char
                }
            } else {
                if ($inQuote) {
                    $currentQuote += $char
                } else {
                    $writeLine += $char
                }
            }
        }
        Write-Output $writeLine
    }
    end {
        # End block: Post-processing
        # - Nothing specific
    }
}
# Set alias
[string] $tmpAliasName = "qsed"
[string] $tmpCmdName   = "Replace-InQuote"
[string] $tmpCmdPath   = Join-Path `
    -Path $PSScriptRoot `
    -ChildPath $MyInvocation.MyCommand.Name `
    | Resolve-Path -Relative
if ($IsWindows) { $tmpCmdPath = $tmpCmdPath.Replace('\', '/') }
# Does alias already exist?
if ((Get-Command -Name $tmpAliasName -ErrorAction SilentlyContinue).Count -gt 0) {
    try {
        if ((Get-Command -Name $tmpAliasName).CommandType -eq "Alias") {
            if ((Get-Command -Name $tmpAliasName).ReferencedCommand.Name -eq $tmpCmdName) {
                Set-Alias -Name $tmpAliasName -Value $tmpCmdName -PassThru `
                    | ForEach-Object {
                        Write-Host "$($_.DisplayName)" -ForegroundColor Green
                    }
            } else {
                throw
            }
        } elseif ("$((Get-Command -Name $tmpAliasName).Name)" -match '\.exe$') {
            Set-Alias -Name $tmpAliasName -Value $tmpCmdName -PassThru `
                | ForEach-Object {
                    Write-Host "$($_.DisplayName)" -ForegroundColor Green
                }
        } else {
            throw
        }
    } catch {
        Write-Error "Alias ""$tmpAliasName ($((Get-Command -Name $tmpAliasName).ReferencedCommand.Name))"" already exists. Please change the alias by editing the end of the file: ""$tmpCmdPath""" -ErrorAction Stop
    } finally {
        Remove-Variable -Name "tmpAliasName" -Force
        Remove-Variable -Name "tmpCmdName" -Force
    }
} else {
    Set-Alias -Name $tmpAliasName -Value $tmpCmdName -PassThru `
        | ForEach-Object {
            Write-Host "$($_.DisplayName)" -ForegroundColor Green
        }
    Remove-Variable -Name "tmpAliasName" -Force
    Remove-Variable -Name "tmpCmdName" -Force
}
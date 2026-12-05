<#
.SYNOPSIS
    Saves an image from the Windows clipboard to a file with optional resizing,
    format conversion, and post-save actions.

.DESCRIPTION
    clip2img reads a bitmap image from the Windows clipboard and saves it to disk
    as PNG, JPG, or WEBP. It supports automatic timestamp prefixing, aspect-ratio-preserving
    width constraints for high-DPI screenshots, Markdown link generation, and opening
    the saved image or destination directory.

    Constraints and Requirements:
    - Windows only ($IsWindows must be true).
    - Requires a Single-Threaded Apartment (STA) PowerShell session (pwsh -STA).
    - Existing files are NOT overwritten unless -Force is explicitly specified.
    - -Name accepts only a single filename without directory separators to prevent
      writing outside the target -Directory.
    - WEBP encoding requires .NET / GDI+ codec support on the host OS; if unsupported
      by System.Drawing, an informative error is thrown.
    - -View and -MSPaint are mutually exclusive when launching post-save viewers;
      -View takes precedence if both are specified.

.PARAMETER Directory
    Target directory where the image will be saved. Defaults to "$HOME\Pictures".
    Supports environment variables and "~" expansion.

.PARAMETER Name
    Output filename (with or without extension). Any extension provided is replaced
    by the extension matching -Format. Must not contain directory separators.
    Defaults to "clip-yyyy-MM-dd-HHmmssfff".

.PARAMETER Prefix
    Static string prepended to the output filename.

.PARAMETER AutoPrefix
    Prepends a formatted timestamp and delimiter before the filename (and after -Prefix).

.PARAMETER AutoPrefixFormat
    dot NET date/time format string used when -AutoPrefix is enabled. Defaults to "yyyy-MM-dd".

.PARAMETER AutoPrefixDelimiter
    Delimiter placed between the auto-generated timestamp and the base filename.
    Defaults to "_".

.PARAMETER Format
    Output image format: PNG, JPG, or WEBP. Defaults to "PNG".

.PARAMETER JpegQuality
    Compression quality (1 to 100) used when -Format is JPG. Defaults to 90.

.PARAMETER MaxWidth
    Maximum width in pixels. If the clipboard image is wider than -MaxWidth, it is
    proportionally scaled down using high-quality bicubic interpolation. Images narrower
    than or equal to -MaxWidth are never upscaled.

.PARAMETER CreateDirectory
    Creates the target -Directory if it does not already exist.

.PARAMETER Force
    Overwrites the destination file if it already exists.

.PARAMETER Markdown
    Copies a relative-path Markdown image link (![alt](path)) with URI-escaped
    segments to the clipboard. Takes precedence over -Clip.

.PARAMETER Clip
    Copies the saved filename (or full path when combined with -FullPath) to the clipboard.

.PARAMETER FullPath
    When used with -Clip, copies the full file path instead of just the filename.

.PARAMETER DirView
    Opens the target directory in Windows File Explorer after saving.

.PARAMETER View
    Opens the saved image file with the default associated viewer.

.PARAMETER MSPaint
    Opens the saved image file in mspaint.exe (ignored if -View is also specified).

.EXAMPLE
    clip2img

    Saves the clipboard image as "clip-yyyy-MM-dd-HHmmssfff.png" in "$HOME\Pictures".
    Fails if the directory does not exist or if the target file already exists.

.EXAMPLE
    clip2img -Directory ./assets -MaxWidth 1280 -Format JPG -JpegQuality 85 -Markdown -CreateDirectory

    Scales a 4K screenshot down to a maximum width of 1280px, saves it as a JPEG in
    ".\assets" (creating the directory if needed), and copies the relative Markdown
    image link to the clipboard.

.EXAMPLE
    clip2img -Directory ~/Pictures -Name "diagram" -AutoPrefix -Clip -FullPath -DirView

    Saves "yyyy-MM-dd_diagram.png" in "~/Pictures", copies its full path to the
    clipboard, and opens the folder in File Explorer.

.EXAMPLE
    clip2img -Name "annotated.png" -MSPaint -Force

    Overwrites "annotated.png" in "$HOME/Pictures" and opens it in Microsoft Paint.

.EXAMPLE
    pwsh -STA -Command "Invoke-Pester -Path ./clip2img_function.Tests.ps1 -Output Detailed"

.LINK
    clip2file, clip2push, clip2shortcut, clip2img, clip2txt, clip2normalize
#>
function clip2img {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Position = 0)]
        [ValidateNotNullOrEmpty()]
        [Alias('d')]
        [string] $Directory = (Join-Path $HOME 'Pictures'),

        [Alias('n')]
        [string] $Name,

        [string] $Prefix = '',

        [switch] $AutoPrefix,

        [string] $AutoPrefixFormat = 'yyyy-MM-dd',

        [string] $AutoPrefixDelimiter = '_',

        [ValidateSet('PNG', 'JPG', 'WEBP')]
        [string] $Format = 'PNG',

        [ValidateRange(1, 100)]
        [int] $JpegQuality = 90,

        [ValidateRange(1, 32768)]
        [int] $MaxWidth,

        [switch] $CreateDirectory,

        [switch] $Force,

        [switch] $Markdown,

        [switch] $Clip,

        [switch] $FullPath,

        [Alias('i')]
        [switch] $DirView,

        [Alias('v')]
        [switch] $View,

        [Alias('p')]
        [switch] $MSPaint
    )

    begin {
        # Guard against non-Windows platforms before touching WinForms/GDI+.
        if (-not $IsWindows) {
            throw 'clip2img requires Windows because it uses the Windows clipboard.'
        }

        # OLE clipboard APIs require a Single-Threaded Apartment (STA) thread.
        $thread = [System.Threading.Thread]::CurrentThread
        if ($thread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
            throw 'Clipboard access requires an STA session. Start PowerShell 7 with: pwsh -STA'
        }

        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        Add-Type -AssemblyName System.Drawing.Common -ErrorAction Stop
    }

    process {
        # 1. Resolve and validate the destination directory.
        $expandedDirectory = [Environment]::ExpandEnvironmentVariables($Directory).Replace('~', $HOME)

        if (-not (Test-Path -LiteralPath $expandedDirectory -PathType Container)) {
            if ($CreateDirectory) {
                $null = New-Item -ItemType Directory -Path $expandedDirectory -Force
            }
            else {
                throw "Directory does not exist: $expandedDirectory (use -CreateDirectory to create it)"
            }
        }

        $resolvedDirectory = (Resolve-Path -LiteralPath $expandedDirectory -ErrorAction Stop).ProviderPath

        # 2. Construct and sanitize the output filename.
        # Restrict -Name to a bare filename (no directory separators) to prevent path traversal.
        if ([string]::IsNullOrWhiteSpace($Name)) {
            $baseName = 'clip-' + (Get-Date -Format 'yyyy-MM-dd-HHmmssfff')
        }
        else {
            $baseName = [IO.Path]::GetFileNameWithoutExtension($Name)
            if ([string]::IsNullOrWhiteSpace($baseName)) {
                throw 'Name must contain a valid filename.'
            }
        }

        if ($baseName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $baseName -match '[\\/]') {
            throw "Name contains invalid filename characters: $Name"
        }

        if ($AutoPrefix) {
            try {
                $datePrefix = (Get-Date).ToString($AutoPrefixFormat)
            }
            catch {
                throw "Invalid AutoPrefixFormat: $AutoPrefixFormat. $($_.Exception.Message)"
            }
            $Prefix = $Prefix + $datePrefix + $AutoPrefixDelimiter
        }

        $extension = $Format.ToLowerInvariant()
        $fileName = "$Prefix$baseName.$extension"
        if ($fileName.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $fileName -match '[\\/]') {
            throw "Generated filename is invalid: $fileName"
        }

        $saveFilePath = Join-Path -Path $resolvedDirectory -ChildPath $fileName

        # Fail fast before reading/processing the clipboard if overwrite is disallowed.
        if ((Test-Path -LiteralPath $saveFilePath) -and -not $Force) {
            throw "File already exists: $saveFilePath. Use -Force to overwrite."
        }

        # 3. Retrieve image from the clipboard with retry logic.
        # Another process (e.g., screen capture tool or clipboard manager) may briefly lock the clipboard.
        $clipImage = $null
        for ($attempt = 1; $attempt -le 5 -and $null -eq $clipImage; $attempt++) {
            try {
                $clipImage = [System.Windows.Forms.Clipboard]::GetImage()
            }
            catch [System.Runtime.InteropServices.ExternalException] {
                if ($attempt -eq 5) { throw }
                Start-Sleep -Milliseconds 150
            }
        }

        if ($null -eq $clipImage) {
            throw 'No image was found in the clipboard.'
        }

        # Track the active bitmap reference separately so resized bitmaps are also disposed cleanly.
        $imageToSave = $clipImage
        $resizedImage = $null

        try {
            # 4. Downscale high-DPI images proportionally when -MaxWidth is exceeded.
            # Never upscale smaller images to avoid introducing interpolation blur.
            if ($PSBoundParameters.ContainsKey('MaxWidth') -and $clipImage.Width -gt $MaxWidth) {
                $scaleRatio = $MaxWidth / [double]$clipImage.Width
                $targetHeight = [Math]::Max(1, [int][Math]::Round($clipImage.Height * $scaleRatio))

                $resizedImage = New-Object System.Drawing.Bitmap($MaxWidth, $targetHeight)
                $resizedImage.SetResolution($clipImage.HorizontalResolution, $clipImage.VerticalResolution)

                $graphics = [System.Drawing.Graphics]::FromImage($resizedImage)
                try {
                    $graphics.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
                    $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                    $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
                    $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
                    $graphics.DrawImage($clipImage, 0, 0, $MaxWidth, $targetHeight)
                }
                finally {
                    $graphics.Dispose()
                }

                $imageToSave = $resizedImage
            }

            # 5. Persist the image to disk using the requested encoder.
            if ($PSCmdlet.ShouldProcess($saveFilePath, "Save clipboard image as $Format")) {
                # Use CreateNew when -Force is absent to prevent race-condition overwrites (TOCTOU).
                $fileMode = if ($Force) { [IO.FileMode]::Create } else { [IO.FileMode]::CreateNew }
                $stream = [IO.File]::Open(
                    $saveFilePath,
                    $fileMode,
                    [IO.FileAccess]::Write,
                    [IO.FileShare]::None
                )

                try {
                    switch ($Format) {
                        'PNG' {
                            $imageToSave.Save($stream, [System.Drawing.Imaging.ImageFormat]::Png)
                        }
                        'JPG' {
                            $jpegCodec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() |
                                Where-Object { $_.MimeType -eq 'image/jpeg' } |
                                Select-Object -First 1

                            if ($null -eq $jpegCodec) {
                                throw 'JPEG image encoder is unavailable on this system.'
                            }

                            $encoderParams = New-Object System.Drawing.Imaging.EncoderParameters(1)
                            try {
                                $encoderParams.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter(
                                    [System.Drawing.Imaging.Encoder]::Quality,
                                    [long]$JpegQuality
                                )
                                $imageToSave.Save($stream, $jpegCodec, $encoderParams)
                            }
                            finally {
                                $encoderParams.Dispose()
                            }
                        }
                        'WEBP' {
                            $webpCodec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() |
                                Where-Object { $_.MimeType -eq 'image/webp' } |
                                Select-Object -First 1

                            if ($null -eq $webpCodec) {
                                throw 'WEBP image encoder is not supported by System.Drawing on this OS/runtime. Use PNG or JPG instead.'
                            }

                            $imageToSave.Save($stream, $webpCodec, $null)
                        }
                    }
                }
                finally {
                    $stream.Dispose()
                }
            }
        }
        finally {
            # Always release native GDI+ bitmap handles, even when encoding or I/O fails.
            if ($null -ne $resizedImage) {
                $resizedImage.Dispose()
            }
            $clipImage.Dispose()
        }

        # Exit early if -WhatIf prevented file creation.
        if (-not (Test-Path -LiteralPath $saveFilePath -PathType Leaf)) {
            return
        }

        $file = Get-Item -LiteralPath $saveFilePath

        # 6. Update clipboard with either a Markdown link or the saved filename/path.
        if ($Markdown) {
            # Build a POSIX-style relative path and URI-escape each segment so spaces
            # and non-ASCII characters render reliably in Markdown parsers.
            $relativePath = [IO.Path]::GetRelativePath((Get-Location).Path, $file.FullName)
            $markdownPath = (($relativePath -split '[\\/]' | ForEach-Object {
                [Uri]::EscapeDataString($_)
            }) -join '/')
            $altText = [IO.Path]::GetFileNameWithoutExtension($file.Name) -replace '\\', '\\' -replace '\]', '\]'
            Set-Clipboard -Value "![${altText}]($markdownPath)"
        }
        elseif ($Clip) {
            $clipValue = if ($FullPath) { $file.FullName } else { $file.Name }
            Set-Clipboard -Value $clipValue
        }

        # 7. Execute optional post-save UI actions.
        if ($DirView) {
            Invoke-Item -LiteralPath $resolvedDirectory
        }

        if ($View) {
            Invoke-Item -LiteralPath $file.FullName
        }
        elseif ($MSPaint) {
            Start-Process -FilePath 'mspaint.exe' -ArgumentList @("`"$($file.FullName)`"")
        }

        # Emit FileInfo to support downstream PowerShell pipelines.
        $file
    }
}

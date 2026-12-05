#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
    # Load the function under test from the same directory.
    . "$PSScriptRoot/../src/clip2img_function.ps1"

    # Helper to place a synthetic solid-color bitmap onto the Windows clipboard.
    function Set-TestClipboardBitmap {
        param(
            [int] $Width = 200,
            [int] $Height = 100
        )

        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing.Common

        $bmp = New-Object System.Drawing.Bitmap($Width, $Height)
        $gfx = [System.Drawing.Graphics]::FromImage($bmp)
        try {
            $gfx.Clear([System.Drawing.Color]::CornflowerBlue)
        }
        finally {
            $gfx.Dispose()
        }

        try {
            [System.Windows.Forms.Clipboard]::SetImage($bmp)
        }
        finally {
            $bmp.Dispose()
        }
    }
}

Describe 'clip2img' {
    BeforeEach {
        # Skip hardware/GUI-dependent tests automatically on non-Windows or MTA hosts.
        if (-not $IsWindows) {
            Set-ItResult -Skipped -Because 'clip2img requires Windows.'
            return
        }
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
            Set-ItResult -Skipped -Because 'Clipboard access requires an STA PowerShell session (pwsh -STA).'
            return
        }

        # Use Pester's isolated TestDrive for every test case.
        $script:TestOutDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:TestOutDir -Force | Out-Null

        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.Clipboard]::Clear()
    }

    AfterEach {
        if ($IsWindows -and [System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            [System.Windows.Forms.Clipboard]::Clear()
        }
    }

    Context 'Environment and Input Validation' {
        It 'throws when the clipboard does not contain an image' {
            { clip2img -Directory $script:TestOutDir -Name 'empty' } |
                Should -Throw '*No image was found in the clipboard*'
        }

        It 'throws when target directory does not exist and -CreateDirectory is omitted' {
            $missingDir = Join-Path $script:TestOutDir 'nonexistent'
            { clip2img -Directory $missingDir -Name 'test' } |
                Should -Throw '*Directory does not exist*'
        }

        It 'creates the target directory when -CreateDirectory is specified' {
            Set-TestClipboardBitmap -Width 64 -Height 64
            $newDir = Join-Path $script:TestOutDir 'nested/dir'

            $result = clip2img -Directory $newDir -Name 'created' -CreateDirectory

            Test-Path -LiteralPath $newDir -PathType Container | Should -BeTrue
            $result.Exists | Should -BeTrue
        }

        It 'rejects invalid filename characters in -Name' {
            # Ensure clipboard has an image so execution reaches filename validation.
            Set-TestClipboardBitmap -Width 32 -Height 32

            { clip2img -Directory $script:TestOutDir -Name 'invalid*name.png' } |
                Should -Throw '*invalid filename characters*'
        }

        It 'prevents overwriting an existing file unless -Force is passed' {
            Set-TestClipboardBitmap -Width 50 -Height 50
            $first = clip2img -Directory $script:TestOutDir -Name 'dup'
            $first.Exists | Should -BeTrue

            Set-TestClipboardBitmap -Width 80 -Height 80
            { clip2img -Directory $script:TestOutDir -Name 'dup' } |
                Should -Throw '*File already exists*'

            $overwritten = clip2img -Directory $script:TestOutDir -Name 'dup' -Force
            $overwritten.FullName | Should -Be $first.FullName
        }
    }

    Context 'Image Formats (PNG, JPG, WEBP)' {
        It 'saves a PNG file by default' {
            Set-TestClipboardBitmap -Width 120 -Height 60

            $file = clip2img -Directory $script:TestOutDir -Name 'sample'

            $file.Extension | Should -Be '.png'
            $file.Length | Should -BeGreaterThan 0
        }

        It 'saves a JPG file when -Format JPG is specified' {
            Set-TestClipboardBitmap -Width 300 -Height 150

            $file = clip2img -Directory $script:TestOutDir -Name 'photo.png' -Format JPG -JpegQuality 80

            $file.Name | Should -Be 'photo.jpg'
            $img = [System.Drawing.Image]::FromFile($file.FullName)
            try {
                $img.RawFormat.Guid | Should -Be ([System.Drawing.Imaging.ImageFormat]::Jpeg.Guid)
                $img.Width | Should -Be 300
                $img.Height | Should -Be 150
            }
            finally {
                $img.Dispose()
            }
        }

        It 'saves a WEBP file or throws an explicit codec unsupported error' {
            Set-TestClipboardBitmap -Width 100 -Height 100
            $webpSupported = $null -ne (
                [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() |
                Where-Object { $_.MimeType -eq 'image/webp' }
            )

            if ($webpSupported) {
                $file = clip2img -Directory $script:TestOutDir -Name 'modern' -Format WEBP
                $file.Extension | Should -Be '.webp'
                $file.Exists | Should -BeTrue
            }
            else {
                { clip2img -Directory $script:TestOutDir -Name 'modern' -Format WEBP } |
                    Should -Throw '*WEBP image encoder is not supported*'
            }
        }
    }

    Context 'High-DPI Resizing (-MaxWidth)' {
        It 'proportionally downscales images wider than -MaxWidth' {
            # Simulate a 4K (3840x2160) screenshot.
            Set-TestClipboardBitmap -Width 3840 -Height 2160

            $file = clip2img -Directory $script:TestOutDir -Name '4k_shot' -MaxWidth 1280

            $img = [System.Drawing.Image]::FromFile($file.FullName)
            try {
                $img.Width | Should -Be 1280
                $img.Height | Should -Be 720
            }
            finally {
                $img.Dispose()
            }
        }

        It 'does not upscale images narrower than -MaxWidth' {
            Set-TestClipboardBitmap -Width 640 -Height 480

            $file = clip2img -Directory $script:TestOutDir -Name 'small_shot' -MaxWidth 1280

            $img = [System.Drawing.Image]::FromFile($file.FullName)
            try {
                $img.Width | Should -Be 640
                $img.Height | Should -Be 480
            }
            finally {
                $img.Dispose()
            }
        }
    }

    Context 'Naming, Prefixes, and Clipboard Output' {
        It 'applies -Prefix and -AutoPrefix accurately' {
            Set-TestClipboardBitmap -Width 32 -Height 32

            $file = clip2img -Directory $script:TestOutDir `
                -Prefix 'doc_' `
                -AutoPrefix `
                -AutoPrefixFormat 'yyyyMMdd' `
                -AutoPrefixDelimiter '-' `
                -Name 'screen'

            $expectedDate = (Get-Date).ToString('yyyyMMdd')
            $file.Name | Should -Be "doc_${expectedDate}-screen.png"
        }

        It 'copies filename or full path when -Clip is used' {
            Set-TestClipboardBitmap -Width 32 -Height 32
            $null = clip2img -Directory $script:TestOutDir -Name 'clipname' -Clip
            (Get-Clipboard) | Should -Be 'clipname.png'

            # Re-populate clipboard with a bitmap because the previous -Clip overwrote it with text.
            Set-TestClipboardBitmap -Width 32 -Height 32
            $fileFull = clip2img -Directory $script:TestOutDir -Name 'clipfull' -Clip -FullPath
            (Get-Clipboard) | Should -Be $fileFull.FullName
        }

        It 'copies a URI-escaped relative Markdown link when -Markdown is used' {
            Set-TestClipboardBitmap -Width 32 -Height 32

            Push-Location $script:TestOutDir
            try {
                $subDir = Join-Path $script:TestOutDir 'sub folder'
                $null = clip2img -Directory $subDir -Name 'my shot' -CreateDirectory -Markdown
                (Get-Clipboard) | Should -Be '![my shot](sub%20folder/my%20shot.png)'
            }
            finally {
                Pop-Location
            }
        }
    }
}
param(
    [ValidateSet(32,416)][int]$Size = 416,
    [string]$VivadoBin = 'C:\Xilinx\Vivado\2024.1\bin'
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path "$PSScriptRoot\..\..").Path
$work = New-Item -ItemType Directory -Path (Join-Path $env:TEMP ("inference_8x24_" + [guid]::NewGuid()))
Write-Host "Simulation files: $($work.FullName)"
Push-Location $work.FullName
try {
    python "$root\hardware\testbench\gen_full416_8x24.py" $root $Size
    if ($LASTEXITCODE) { throw 'Reference generation failed' }
    $modules = @(
        'inference_top','Network_Controller','Convolution_Layer_Top','Layer_Controller',
        'Convolution_Engine','Tile_Controller','SystolicArray','MAC','PostProcessor',
        'InputBuffer','Layer_Memory_Interface','MIG_Read_Engine','MIG_Write_Engine',
        'Window_Row_Loader','Spatial_Window_Generator','Line_Buffer','PoolEngine',
        'PoolWordMax','MemPort64ToMig'
    )
    $rtl = $modules | ForEach-Object { Join-Path "$root\hardware\8x24_array\rtl" "$_.sv" }
    & "$VivadoBin\xvlog.bat" -sv $rtl "$root\hardware\testbench\Full416_8x24.sv"
    if ($LASTEXITCODE) { throw 'RTL compilation failed' }
    & "$VivadoBin\xvlog.bat" "$VivadoBin\..\data\verilog\src\glbl.v"
    if ($LASTEXITCODE) { throw 'Global simulation module compilation failed' }
    & "$VivadoBin\xelab.bat" -L xpm Full416_8x24 glbl -s inference
    if ($LASTEXITCODE) { throw 'Elaboration failed' }
    & "$VivadoBin\xsim.bat" inference -runall
    if ($LASTEXITCODE -or !(Select-String -Quiet -Path xsim.log -Pattern '^PASS FULL')) {
        throw 'Inference did not pass all 15 steps'
    }
} finally {
    Pop-Location
}

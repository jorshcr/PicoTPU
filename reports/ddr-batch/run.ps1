param([Parameter(Mandatory)] [string]$Project, [string]$Vivado='C:/Xilinx/Vivado/2024.1')
$ErrorActionPreference='Stop'
$s=$PSScriptRoot
$r=(Resolve-Path "$Project/hardware/rtl").Path
$d=New-Item -ItemType Directory (Join-Path $env:TEMP ('batch-net-'+[guid]::NewGuid()))
Push-Location $d
try {
    & "$Vivado/bin/xvlog.bat" -sv "$Vivado/data/verilog/src/glbl.v" "$s/LayerController.sv" "$r/TileController.sv" "$r/MIG_read.sv" "$r/MIG_write.sv" "$r/TransferEngine.sv" "$s/../ddr-network/ddr_timing.sv" "$s/network_ddr_tb.sv"
    if ($LASTEXITCODE) {throw 'Compilation failed'}
    & "$Vivado/bin/xelab.bat" network_ddr_tb glbl -L xpm -s net
    if ($LASTEXITCODE) {throw 'Elaboration failed'}
    & "$Vivado/bin/xsim.bat" net -testplusarg ROUGH -runall
    if ($LASTEXITCODE -or !(Select-String -Path xsim.log -Pattern '^PASS whole network')) {throw 'Network simulation failed'}
    Copy-Item xsim.log "$s/network_ddr_tb.log"
    python "$s/report.py"
    if ($LASTEXITCODE) {throw 'Report validation failed'}
} finally {Pop-Location}

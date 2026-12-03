param(
    [Parameter(Mandatory)] [string]$Project,
    [string]$Vivado = 'C:/Xilinx/Vivado/2024.1',
    [switch]$Rough, [switch]$DeviceProbe
)
$ErrorActionPreference='Stop'
$Project=(Resolve-Path $Project).Path
$src=$PSScriptRoot
$build=New-Item -ItemType Directory (Join-Path $env:TEMP ('network-ddr-'+[guid]::NewGuid()))
Push-Location $build
try {
    if ($DeviceProbe) {
        python "$src/build_probe.py" $Project $build
        if ($LASTEXITCODE) {throw 'Could not prepare the generated model'}
        $sim=Get-ChildItem "$Project/vivado" -Filter sim_tb_top.v -Recurse |
            Where-Object FullName -Match 'mig_7series_0.*example_design' | Select-Object -First 1
        & "$Vivado/bin/xelab.bat" work.sim_tb_top work.glbl -prj probe.prj -i $sim.DirectoryName -L unisims_ver -L secureip -s netprobe
        $snapshot='netprobe'; $marker='PASS DDR device probe'; $log='probe'
    } else {
        $r=Join-Path $Project 'hardware/rtl'
        & "$Vivado/bin/xvlog.bat" -sv "$Vivado/data/verilog/src/glbl.v" "$r/LayerController.sv" "$r/TileController.sv" "$r/MIG_read.sv" "$r/MIG_write.sv" "$r/TransferEngine.sv" "$src/ddr_timing.sv" "$src/network_ddr_tb.sv"
        if ($LASTEXITCODE) {throw 'Compilation failed'}
        & "$Vivado/bin/xelab.bat" network_ddr_tb glbl -L xpm -s network
        $snapshot='network'; $marker='PASS whole network'; $log='network'
    }
    if ($LASTEXITCODE) {throw 'Elaboration failed'}
    if ($Rough -and !$DeviceProbe) {
        $log="network-rough"
        & "$Vivado/bin/xsim.bat" $snapshot -testplusarg ROUGH -runall
    } else { & "$Vivado/bin/xsim.bat" $snapshot -runall }
    Copy-Item xsim.log "$src/$log.log"
    if ($LASTEXITCODE -or !(Select-String -Path xsim.log -Pattern $marker)) {throw "Simulation failed; see $build"}
    if (!$DeviceProbe) {
        python "$src/summarize.py" "$src/$log.log"
        if ($LASTEXITCODE) {throw 'Coverage check failed'}
    }
} finally { Pop-Location }



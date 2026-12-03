from pathlib import Path
import argparse,re
a=argparse.ArgumentParser()
a.add_argument("project",type=Path);a.add_argument("build",type=Path)
args=a.parse_args(); root=next(args.project.glob("vivado/*.gen/sources_1/ip/mig_7series_0/mig_7series_0"))
sim=root/"example_design/sim"; out=args.build
files={p.name:p for p in root.rglob("*.v")}
lines=[]
for line in (sim/"xsim_files.prj").read_text().splitlines():
    if not line.startswith("verilog"):continue
    _,_,src,*options=line.split()
    name=Path(src).name
    if name=="glbl.v": p=Path("C:/Xilinx/Vivado/2024.1/data/verilog/src/glbl.v")
    else:p=files[name]
    if name=="ddr2_model.v": options += ["-d","MAX_MEM"]
    if name=="example_top.v":
        s=p.read_text(); start=s.index("  mig_7series_v4_2_traffic_gen_top #")
        stop=s.index(");",s.index("u_traffic_gen_top",start))+2
        s=s[:start]+(Path(__file__).parent/"probe.vh").read_text()+s[stop:]
        p=out/name;p.write_text(s)
    if name=="sim_tb_top.v":
        s=p.read_text();i=s.index("wait (init_calib_complete);")
        # The probe owns the post-calibration termination.
        s=s[:i]+s[i:].replace("wait (init_calib_complete);","wait (1'b0);",1)
        p=out/name;p.write_text(s)
    lines.append('verilog work "'+p.as_posix()+'" '+' '.join(options))
(out/'probe.prj').write_text('\n'.join(lines)+'\n')


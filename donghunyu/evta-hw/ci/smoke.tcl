# 라이선스·도구 확인용. XCZU9EG 에 작은 카운터를 합성→배치배선→비트스트림까지.
# ZCU102 의 칩(xczu9eg)은 무료 등급에 없어서, 비트스트림까지 가면 Enterprise
# 라이선스가 실제로 먹는다는 뜻이다. 핀을 정하지 않은 시험 설계라 비트스트림은
# 보드에 올리지 않는다(in-container.sh 가 지운다).
set out [lindex $argv 0]
set part xczu9eg-ffvb1156-2-e

file mkdir $out
set f [open $out/smoke.v w]
puts $f {
module smoke(input clk, input rst, output [7:0] led);
  reg [31:0] c;
  always @(posedge clk) c <= rst ? 32'd0 : c + 32'd1;
  assign led = c[31:24];
endmodule
}
close $f

read_verilog $out/smoke.v
synth_design -top smoke -part $part
create_clock -period 10.000 [get_ports clk]
opt_design
place_design
route_design
report_utilization -file $out/utilization.txt
report_timing_summary -file $out/timing.txt
# 핀·전압을 정하지 않았으므로 이 두 DRC 는 경고로 낮춘다 (시험 설계 전용).
set_property SEVERITY {Warning} [get_drc_checks NSTD-1]
set_property SEVERITY {Warning} [get_drc_checks UCIO-1]
write_bitstream -force $out/smoke.bit
puts "SMOKE_OK $part"

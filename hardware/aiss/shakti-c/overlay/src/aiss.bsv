// AISS accelerator for Shakti-C.
package aiss;
`include "ccore_params.defines"
`include "aiss.defines"

import FIFOF::*;
import FIFO::*;
import GetPut::*;
import Connectable::*;
`ifdef async_rst
import SpecialFIFOs_Modified::*;
`else
import SpecialFIFOs::*;
`endif

import AXI4_Types::*;
import Semi_FIFOF::*;
import ccore_types::*;
import fpu_fm_add_sub::*;

interface Ifc_aiss;
  interface AXI4_Master_IFC#(`paddr, `axi4_id_width, `buswidth, `USERSPACE) master;
  interface AXI4_Slave_IFC#(`paddr, `axi4_id_width, `buswidth, `USERSPACE) slave;
endinterface

typedef enum {
  Idle,
  DescFetch,
  DescWait,
  VecAReq,
  VecAResp,
  VecBReq,
  VecBResp,
  VecCalcStart,
  VecCalcWait,
  VecWReq,
  VecWResp,
  MmInit,
  MmAReq,
  MmAResp,
  MmBReq,
  MmBResp,
  MmMulStart,
  MmMulWait,
  MmAccStart,
  MmAccWait,
  MmWReq,
  MmWResp,
  Resp
} AISSState deriving (Bits, Eq, FShow);

function Tuple3#(Bit#(1), Bit#(8), Bit#(23)) fn_f32(Bit#(32) x);
  return tuple3(x[31], x[30:23], x[22:0]);
endfunction

function Tuple3#(Bit#(1), Bit#(8), Bit#(23)) fn_zero();
  return tuple3(0, 0, 0);
endfunction

function Bit#(5) fn_f32_flags(Bit#(32) x);
  Bit#(8)  e = x[30:23];
  Bit#(23) m = x[22:0];
  Bool expZ = (e == 0);
  Bool manZ = (m == 0);
  Bool expO = (e == 8'hFF);
  Bool top  = (m[22] == 1);
  return {pack(expZ && !manZ),
          pack(expZ && manZ),
          pack(expO && top),
          pack(expO && manZ),
          pack(expO && !top && !manZ)};
endfunction

function Tuple3#(Bit#(5), Bit#(5), Bit#(5)) fn_flags2(Bit#(32) a, Bit#(32) b);
  return tuple3(fn_f32_flags(a), fn_f32_flags(b), fn_f32_flags(0));
endfunction

function Bit#(32) fn_relu(Bit#(32) x);
  Bool inf = (x[30:23] == 8'hFF);
  Bool nan = inf && (x[22:0] != 0);
  Bool pos = (x[31] == 0) && (x[30:0] != 0) && !nan;
  return pos ? x : 32'd0;
endfunction

(*synthesize*)
module mkaiss(Ifc_aiss);
  AXI4_Master_Xactor_IFC#(`paddr, `axi4_id_width, `buswidth, `USERSPACE) m_xactor <- mkAXI4_Master_Xactor;
  AXI4_Slave_Xactor_IFC#(`paddr, `axi4_id_width, `buswidth, `USERSPACE) s_xactor <- mkAXI4_Slave_Xactor;
  Ifc_fpu_fm_add_sub#(32, 23, 8) fma <- mkfpu_fm_add_sub;

  Reg#(AISSState) rg_state <- mkReg(Idle);
  Reg#(Bit#(64))  rg_desc <- mkReg(0);
  Reg#(Bit#(3))   rg_op <- mkReg(0);
  Reg#(Bit#(`axi4_id_width)) rg_bid <- mkReg(0);
  Reg#(Bit#(`USERSPACE)) rg_buser <- mkReg(0);
  Reg#(Bool) rg_err <- mkReg(False);

  Reg#(Bit#(3)) rg_desc_idx <- mkReg(0);
  Reg#(Bit#(64)) rg_a <- mkReg(0);
  Reg#(Bit#(64)) rg_b <- mkReg(0);
  Reg#(Bit#(64)) rg_out <- mkReg(0);
  Reg#(Bit#(64)) rg_dm <- mkReg(0);
  Reg#(Bit#(64)) rg_dk <- mkReg(0);
  Reg#(Bit#(64)) rg_dn <- mkReg(0);

  Reg#(Bit#(64)) rg_i <- mkReg(0);
  Reg#(Bit#(64)) rg_m <- mkReg(0);
  Reg#(Bit#(64)) rg_n <- mkReg(0);
  Reg#(Bit#(64)) rg_k <- mkReg(0);
  Reg#(Bit#(64)) rg_addr <- mkReg(0);
  Reg#(Bit#(32)) rg_aval <- mkReg(0);
  Reg#(Bit#(32)) rg_bval <- mkReg(0);
  Reg#(Bit#(32)) rg_acc  <- mkReg(0);
  Reg#(Bit#(32)) rg_res  <- mkReg(0);

  function Action fa_start_add(Bit#(32) a, Bit#(32) b);
    action
      fma._start(fn_f32(a), fn_f32(32'h3f800000), fn_f32(b),
                 3'b000, 1'b0, 1'b0, 1'b0, 1'b0,
                 tuple3(fn_f32_flags(a), fn_f32_flags(32'h3f800000), fn_f32_flags(b)));
    endaction
  endfunction

  function Action fa_start_mul(Bit#(32) a, Bit#(32) b);
    action
      fma._start(fn_f32(a), fn_f32(b), fn_zero(), 3'b000, 1'b1, 1'b0, 1'b1, 1'b0, fn_flags2(a, b));
    endaction
  endfunction

  rule rl_slave_rd (s_xactor.o_rd_addr.notEmpty && s_xactor.i_rd_data.notFull);
    let ar = s_xactor.o_rd_addr.first;
    s_xactor.o_rd_addr.deq;
    s_xactor.i_rd_data.enq(AXI4_Rd_Data {
      rresp: AXI4_DECERR, rdata: 0, rlast: True, ruser: 0, rid: ar.arid});
  endrule

  rule rl_cmd (rg_state == Idle && s_xactor.o_wr_addr.notEmpty &&
               s_xactor.o_wr_data.notEmpty && s_xactor.i_wr_resp.notFull);
    let aw = s_xactor.o_wr_addr.first;
    let w  = s_xactor.o_wr_data.first;
    s_xactor.o_wr_addr.deq;
    s_xactor.o_wr_data.deq;
    if (aw.awaddr >= `AISSBase && aw.awaddr <= `AISSEnd && w.wstrb != 0) begin
      rg_desc <= w.wdata;
      rg_op   <= truncate((aw.awaddr - `AISSBase) >> 3);
      rg_bid  <= aw.awid;
      rg_buser <= aw.awuser;
      rg_desc_idx <= 0;
      rg_err <= False;
      rg_state <= DescFetch;
    end
    else begin
      s_xactor.i_wr_resp.enq(AXI4_Wr_Resp {
        bresp: AXI4_SLVERR, buser: aw.awuser, bid: aw.awid});
    end
  endrule

  rule rl_desc_req (rg_state == DescFetch && m_xactor.i_rd_addr.notFull);
    Bit#(64) addr = rg_desc + zeroExtend(rg_desc_idx) * 8;
    m_xactor.i_rd_addr.enq(AXI4_Rd_Addr {
      araddr: truncate(addr & ~64'd7), aruser: 0, arprot: 0,
      arsize: 3, arlen: 0, arburst: 2'b01, arid: 0});
    rg_state <= DescWait;
  endrule

  rule rl_desc_resp (rg_state == DescWait && m_xactor.o_rd_data.notEmpty);
    let r = m_xactor.o_rd_data.first;
    m_xactor.o_rd_data.deq;
    if (r.rresp != AXI4_OKAY) begin
      rg_err <= True;
      rg_state <= Resp;
    end
    else begin
      case (rg_desc_idx)
        0: rg_a <= r.rdata;
        1: rg_b <= r.rdata;
        2: rg_out <= r.rdata;
        3: rg_dm <= r.rdata;
        4: rg_dk <= r.rdata;
        5: rg_dn <= r.rdata;
      endcase
      if (rg_desc_idx == 5) begin
        if (rg_op == 3) begin
          rg_m <= 0; rg_n <= 0; rg_k <= 0; rg_acc <= 0;
          rg_state <= MmInit;
        end
        else begin
          rg_i <= 0;
          rg_state <= VecAReq;
        end
      end
      else begin
        rg_desc_idx <= rg_desc_idx + 1;
        rg_state <= DescFetch;
      end
    end
  endrule

  rule rl_vec_a_req (rg_state == VecAReq && m_xactor.i_rd_addr.notFull);
    Bit#(64) addr = rg_a + (rg_i << 2);
    rg_addr <= addr;
    m_xactor.i_rd_addr.enq(AXI4_Rd_Addr {
      araddr: truncate(addr & ~64'd7), aruser: 0, arprot: 0,
      arsize: 3, arlen: 0, arburst: 2'b01, arid: 0});
    rg_state <= VecAResp;
  endrule

  rule rl_vec_a_resp (rg_state == VecAResp && m_xactor.o_rd_data.notEmpty);
    let r = m_xactor.o_rd_data.first;
    m_xactor.o_rd_data.deq;
    if (r.rresp != AXI4_OKAY) begin
      rg_err <= True; rg_state <= Resp;
    end
    else begin
      rg_aval <= (rg_addr[2] == 1) ? r.rdata[63:32] : r.rdata[31:0];
      if (rg_op == 1) rg_state <= VecCalcStart;
      else rg_state <= VecBReq;
    end
  endrule

  rule rl_vec_b_req (rg_state == VecBReq && m_xactor.i_rd_addr.notFull);
    Bit#(64) addr = rg_b + (rg_i << 2);
    rg_addr <= addr;
    m_xactor.i_rd_addr.enq(AXI4_Rd_Addr {
      araddr: truncate(addr & ~64'd7), aruser: 0, arprot: 0,
      arsize: 3, arlen: 0, arburst: 2'b01, arid: 0});
    rg_state <= VecBResp;
  endrule

  rule rl_vec_b_resp (rg_state == VecBResp && m_xactor.o_rd_data.notEmpty);
    let r = m_xactor.o_rd_data.first;
    m_xactor.o_rd_data.deq;
    if (r.rresp != AXI4_OKAY) begin
      rg_err <= True; rg_state <= Resp;
    end
    else begin
      rg_bval <= (rg_addr[2] == 1) ? r.rdata[63:32] : r.rdata[31:0];
      rg_state <= VecCalcStart;
    end
  endrule

  rule rl_vec_calc_start (rg_state == VecCalcStart);
    if (rg_op == 0) begin
      fa_start_add(rg_aval, rg_bval);
      rg_state <= VecCalcWait;
    end
    else if (rg_op == 1) begin
      rg_res <= fn_relu(rg_aval);
      rg_state <= VecWReq;
    end
    else begin
      fa_start_mul(rg_aval, rg_bval);
      rg_state <= VecCalcWait;
    end
  endrule

  rule rl_vec_calc_wait (rg_state == VecCalcWait);
    rg_res <= fma.get_result().final_result;
    rg_state <= VecWReq;
  endrule

  rule rl_vec_w_req (rg_state == VecWReq && m_xactor.i_wr_addr.notFull && m_xactor.i_wr_data.notFull);
    Bit#(64) addr = rg_out + (rg_i << 2);
    Bit#(64) data = zeroExtend(rg_res) << (addr[2] == 1 ? 32 : 0);
    Bit#(8)  strb = (addr[2] == 1) ? 8'hF0 : 8'h0F;
    m_xactor.i_wr_addr.enq(AXI4_Wr_Addr {
      awaddr: truncate(addr & ~64'd7), awuser: 0, awprot: 0, awlen: 0,
      awsize: 3, awburst: 2'b01, awid: 0});
    m_xactor.i_wr_data.enq(AXI4_Wr_Data {
      wdata: data, wstrb: strb, wid: 0, wlast: True});
    rg_state <= VecWResp;
  endrule

  rule rl_vec_w_resp (rg_state == VecWResp && m_xactor.o_wr_resp.notEmpty);
    let b = m_xactor.o_wr_resp.first;
    m_xactor.o_wr_resp.deq;
    if (b.bresp != AXI4_OKAY) begin
      rg_err <= True; rg_state <= Resp;
    end
    else if ((rg_i + 1) == rg_dm) rg_state <= Resp;
    else begin
      rg_i <= rg_i + 1;
      rg_state <= VecAReq;
    end
  endrule

  rule rl_mm_init (rg_state == MmInit);
    rg_acc <= 0;
    rg_k <= 0;
    rg_state <= MmAReq;
  endrule

  rule rl_mm_a_req (rg_state == MmAReq && m_xactor.i_rd_addr.notFull);
    Bit#(64) addr = rg_a + (rg_m * rg_dk + rg_k) * 4;
    rg_addr <= addr;
    m_xactor.i_rd_addr.enq(AXI4_Rd_Addr {
      araddr: truncate(addr & ~64'd7), aruser: 0, arprot: 0,
      arsize: 3, arlen: 0, arburst: 2'b01, arid: 0});
    rg_state <= MmAResp;
  endrule

  rule rl_mm_a_resp (rg_state == MmAResp && m_xactor.o_rd_data.notEmpty);
    let r = m_xactor.o_rd_data.first;
    m_xactor.o_rd_data.deq;
    if (r.rresp != AXI4_OKAY) begin
      rg_err <= True; rg_state <= Resp;
    end
    else begin
      rg_aval <= (rg_addr[2] == 1) ? r.rdata[63:32] : r.rdata[31:0];
      rg_state <= MmBReq;
    end
  endrule

  rule rl_mm_b_req (rg_state == MmBReq && m_xactor.i_rd_addr.notFull);
    Bit#(64) addr = rg_b + (rg_k * rg_dn + rg_n) * 4;
    rg_addr <= addr;
    m_xactor.i_rd_addr.enq(AXI4_Rd_Addr {
      araddr: truncate(addr & ~64'd7), aruser: 0, arprot: 0,
      arsize: 3, arlen: 0, arburst: 2'b01, arid: 0});
    rg_state <= MmBResp;
  endrule

  rule rl_mm_b_resp (rg_state == MmBResp && m_xactor.o_rd_data.notEmpty);
    let r = m_xactor.o_rd_data.first;
    m_xactor.o_rd_data.deq;
    if (r.rresp != AXI4_OKAY) begin
      rg_err <= True; rg_state <= Resp;
    end
    else begin
      rg_bval <= (rg_addr[2] == 1) ? r.rdata[63:32] : r.rdata[31:0];
      rg_state <= MmMulStart;
    end
  endrule

  rule rl_mm_mul_start (rg_state == MmMulStart);
    fa_start_mul(rg_aval, rg_bval);
    rg_state <= MmMulWait;
  endrule

  rule rl_mm_mul_wait (rg_state == MmMulWait);
    rg_bval <= fma.get_result().final_result;
    rg_state <= MmAccStart;
  endrule

  rule rl_mm_acc_start (rg_state == MmAccStart);
    fa_start_add(rg_acc, rg_bval);
    rg_state <= MmAccWait;
  endrule

  rule rl_mm_acc_wait (rg_state == MmAccWait);
    let r = fma.get_result().final_result;
    rg_acc <= r;
    if ((rg_k + 1) == rg_dk) begin
      rg_res <= r;
      rg_state <= MmWReq;
    end
    else begin
      rg_k <= rg_k + 1;
      rg_state <= MmAReq;
    end
  endrule

  rule rl_mm_w_req (rg_state == MmWReq && m_xactor.i_wr_addr.notFull && m_xactor.i_wr_data.notFull);
    Bit#(64) addr = rg_out + (rg_m * rg_dn + rg_n) * 4;
    Bit#(64) data = zeroExtend(rg_res) << (addr[2] == 1 ? 32 : 0);
    Bit#(8)  strb = (addr[2] == 1) ? 8'hF0 : 8'h0F;
    m_xactor.i_wr_addr.enq(AXI4_Wr_Addr {
      awaddr: truncate(addr & ~64'd7), awuser: 0, awprot: 0, awlen: 0,
      awsize: 3, awburst: 2'b01, awid: 0});
    m_xactor.i_wr_data.enq(AXI4_Wr_Data {
      wdata: data, wstrb: strb, wid: 0, wlast: True});
    rg_state <= MmWResp;
  endrule

  rule rl_mm_w_resp (rg_state == MmWResp && m_xactor.o_wr_resp.notEmpty);
    let b = m_xactor.o_wr_resp.first;
    m_xactor.o_wr_resp.deq;
    if (b.bresp != AXI4_OKAY) begin
      rg_err <= True; rg_state <= Resp;
    end
    else if ((rg_n + 1) == rg_dn) begin
      rg_n <= 0;
      rg_k <= 0;
      rg_acc <= 0;
      if ((rg_m + 1) == rg_dm) rg_state <= Resp;
      else begin
        rg_m <= rg_m + 1;
        rg_state <= MmAReq;
      end
    end
    else begin
      rg_n <= rg_n + 1;
      rg_k <= 0;
      rg_acc <= 0;
      rg_state <= MmAReq;
    end
  endrule

  rule rl_resp (rg_state == Resp && s_xactor.i_wr_resp.notFull);
    s_xactor.i_wr_resp.enq(AXI4_Wr_Resp {
      bresp: rg_err ? AXI4_SLVERR : AXI4_OKAY, buser: rg_buser, bid: rg_bid});
    rg_state <= Idle;
  endrule

  interface master = m_xactor.axi_side;
  interface slave  = s_xactor.axi_side;
endmodule
endpackage

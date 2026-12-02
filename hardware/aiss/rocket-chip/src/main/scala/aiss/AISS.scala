// AISS — AI-Instruction Set Sub-extension accelerator for Rocket Chip.
//
// A RoCC accelerator attached to the custom-0 opcode space. Unlike the
// flat 7-register form of the standalone ai-compiler, RoCC only delivers
// rs1/rs2 values, so the command carries a *descriptor pointer*:
//
//   rs1  = address of a 6-word (48 byte) descriptor block in memory
//   rs2  = op selector value: 0 = add, 1 = relu, 2 = mul, 3 = matmul
//          (this is the *value* in rs2, not the 5-bit register field)
//   rd/xd = optional response
//
// Descriptor layout (little endian, 8 bytes per word):
//   [0] A    pointer to srcA (or A matrix)
//   [1] B    pointer to srcB (or B matrix)
//   [2] OUT  pointer to destination
//   [3] N    vector length   (matmul: M)
//   [4] K    matmul: K       (unused for vector ops)
//   [5] N2   matmul: N       (unused for vector ops)
//
// Datapath: hardfloat AddRecFN / MulRecFN / CompareRecFN over IEEE binary32,
// bit-exact with rvss and the -O0 scalar path. Memory traffic is one f32
// element per request through the tile's L1D (RoCC mem port).

package freechips.rocketchip.aiss

import chisel3._
import chisel3.util._

import freechips.rocketchip.config.Parameters
import freechips.rocketchip.rocket._
import freechips.rocketchip.tile._

class AISSAccelerator(opcodes: OpcodeSet)(implicit p: Parameters) extends LazyRoCC(opcodes) {
  override lazy val module = new AISSAcceleratorModuleImp(this)
}

class AISSAcceleratorModuleImp(outer: AISSAccelerator)(implicit p: Parameters)
    extends LazyRoCCModuleImp(outer) with HasCoreParameters {

  val expWidth = 8
  val sigWidth = 24          // IEEE binary32
  val tagBits  = io.mem.req.bits.tag.getWidth

  // ---------------------------------------------------------------- registers
  val descPtr  = RegInit(0.U(coreMaxAddrBits.W))
  val dA       = RegInit(0.U(coreMaxAddrBits.W))
  val dB       = RegInit(0.U(coreMaxAddrBits.W))
  val dOut     = RegInit(0.U(coreMaxAddrBits.W))
  val dM       = RegInit(0.U(xLen.W))          // desc[3]: vector len / matmul M
  val dK       = RegInit(0.U(xLen.W))          // desc[4]
  val dN       = RegInit(0.U(xLen.W))          // desc[5]
  val opReg    = RegInit(0.U(5.W))
  val rdReg    = RegInit(0.U(5.W))
  val wantResp = RegInit(false.B)
  val descIdx  = RegInit(0.U(3.W))
  val dprvReg  = RegInit(0.U(PRV.SZ.W))
  val dvReg    = RegInit(false.B)

  val aReg = RegInit(0.U(32.W))
  val bReg = RegInit(0.U(32.W))
  val pReg = RegInit(0.U(32.W))
  val accReg = RegInit(0.U(32.W))
  val resReg = RegInit(0.U(32.W))
  val iReg = RegInit(0.U(xLen.W))
  val mReg = RegInit(0.U(xLen.W))
  val nReg = RegInit(0.U(xLen.W))
  val kReg = RegInit(0.U(xLen.W))

  // ------------------------------------------------------- hardfloat datapath
  val fadd = Module(new hardfloat.AddRecFN(expWidth, sigWidth))
  val fmul = Module(new hardfloat.MulRecFN(expWidth, sigWidth))
  val fcmp = Module(new hardfloat.CompareRecFN(expWidth, sigWidth))

  val zeroFN = hardfloat.recFNFromFN(expWidth, sigWidth, 0.U(32.W)).asUInt

  fadd.io.subOp         := false.B
  fadd.io.roundingMode  := hardfloat.consts.round_near_even
  fadd.io.detectTininess := hardfloat.consts.tininess_afterRounding
  val addA = Mux(opReg === 3.U, accReg, aReg)
  val addB = Mux(opReg === 3.U, pReg, bReg)
  fadd.io.a := hardfloat.recFNFromFN(expWidth, sigWidth, addA).asUInt
  fadd.io.b := hardfloat.recFNFromFN(expWidth, sigWidth, addB).asUInt

  fmul.io.roundingMode  := hardfloat.consts.round_near_even
  fmul.io.detectTininess := hardfloat.consts.tininess_afterRounding
  fmul.io.a := hardfloat.recFNFromFN(expWidth, sigWidth, aReg).asUInt
  fmul.io.b := hardfloat.recFNFromFN(expWidth, sigWidth, bReg).asUInt

  // rvss semantics:  ai.relu(x) = (x > 0) ? x : +0.0   (NaN and -0.0 -> +0.0)
  fcmp.io.signaling := false.B
  fcmp.io.a := hardfloat.recFNFromFN(expWidth, sigWidth, aReg).asUInt
  fcmp.io.b := zeroFN

  val addOut  = hardfloat.fNFromRecFN(expWidth, sigWidth, fadd.io.out).asUInt
  val mulOut  = hardfloat.fNFromRecFN(expWidth, sigWidth, fmul.io.out).asUInt
  val reluOut = Mux(fcmp.io.gt, aReg, 0.U(32.W))

  val vectorOut = MuxLookup(opReg, addOut, Seq(
    1.U -> reluOut,
    2.U -> mulOut))

  // ------------------------------------------------------------ memory state
  val reqV    = WireInit(false.B)
  val reqCmd  = WireInit(M_XRD)
  val reqAddr = WireInit(0.U(coreMaxAddrBits.W))
  val reqTag  = WireInit(0.U(tagBits.W))
  val reqSize = WireInit(2.U)
  val reqData = WireInit(0.U(coreDataBits.W))
  val reqMask = WireInit(0.U(coreDataBytes.W))

  def a4(base: UInt, idx: UInt): UInt = base + (idx << 2)

  def askRead(addr: UInt, tag: Int, size: Int = 2): Unit = {
    reqV    := true.B
    reqCmd  := M_XRD
    reqAddr := addr
    reqTag  := tag.U
    reqSize := size.U
    reqData := 0.U
    reqMask := 0.U
  }

  def askWrite(addr: UInt, data: UInt): Unit = {
    val shift = Mux(addr(2), 32.U, 0.U)
    reqV    := true.B
    reqCmd  := M_XWR
    reqAddr := addr
    reqTag  := 3.U
    reqSize := 2.U
    reqData := (data << shift)(coreDataBits - 1, 0)
    reqMask := Mux(addr(2), "hF0".U(coreDataBytes.W), "h0F".U(coreDataBytes.W))
  }

  val rdData = io.mem.resp.bits.data(31, 0)

  // -------------------------------------------------------------------- FSM
  val sIdle :: sDesc :: sDescW :: sVecA :: sVecAW :: sVecB :: sVecBW :: sCalc :: sVecSt :: sMmInit :: sMmA :: sMmAW :: sMmB :: sMmBW :: sMmMul :: sMmAcc :: sMmSt :: sResp :: Nil = Enum(18)
  val state = RegInit(sIdle)

  io.cmd.ready := (state === sIdle)
  when (io.cmd.fire()) {
    descPtr  := io.cmd.bits.rs1
    opReg    := io.cmd.bits.rs2
    rdReg    := io.cmd.bits.inst.rd
    wantResp := io.cmd.bits.inst.xd
    dprvReg  := io.cmd.bits.status.dprv
    dvReg    := io.cmd.bits.status.dv
    descIdx  := 0.U
    state    := sDesc
  }

  // ---- descriptor fetch ----------------------------------------------------
  when (state === sDesc) {
    askRead(descPtr + (descIdx << 3), 0, 3)
    when (io.mem.req.fire()) { state := sDescW }
  }
  when (state === sDescW) {
    when (io.mem.resp.valid && io.mem.resp.bits.tag === 0.U) {
      switch (descIdx) {
        is (0.U) { dA   := io.mem.resp.bits.data }
        is (1.U) { dB   := io.mem.resp.bits.data }
        is (2.U) { dOut := io.mem.resp.bits.data }
        is (3.U) { dM   := io.mem.resp.bits.data }
        is (4.U) { dK   := io.mem.resp.bits.data }
        is (5.U) { dN   := io.mem.resp.bits.data }
      }
      when (descIdx === 5.U) {
        iReg := 0.U
        mReg := 0.U
        nReg := 0.U
        kReg := 0.U
        accReg := 0.U
        state := Mux(opReg === 3.U, sMmInit, sVecA)
      }.otherwise {
        descIdx := descIdx + 1.U
        state   := sDesc
      }
    }
  }

  // ---- vector ops: add / mul / relu ---------------------------------------
  when (state === sVecA) {
    askRead(a4(dA, iReg), 1)
    when (io.mem.req.fire()) { state := sVecAW }
  }
  when (state === sVecAW) {
    when (io.mem.resp.valid && io.mem.resp.bits.tag === 1.U) {
      aReg  := rdData
      state := Mux(opReg === 1.U, sCalc, sVecB)
    }
  }
  when (state === sVecB) {
    askRead(a4(dB, iReg), 2)
    when (io.mem.req.fire()) { state := sVecBW }
  }
  when (state === sVecBW) {
    when (io.mem.resp.valid && io.mem.resp.bits.tag === 2.U) {
      bReg  := rdData
      state := sCalc
    }
  }
  when (state === sCalc) {
    resReg := vectorOut
    state  := sVecSt
  }
  when (state === sVecSt) {
    askWrite(a4(dOut, iReg), resReg)
    when (io.mem.req.fire()) {
      when (iReg + 1.U === dM) {
        state := sResp
      }.otherwise {
        iReg  := iReg + 1.U
        state := sVecA
      }
    }
  }

  // ---- matmul: OUT[m,n] = sum_k A[m,k] * B[k,n] ---------------------------
  when (state === sMmInit) {
    accReg := 0.U
    kReg   := 0.U
    state  := sMmA
  }
  when (state === sMmA) {
    askRead(a4(dA, mReg * dK + kReg), 1)
    when (io.mem.req.fire()) { state := sMmAW }
  }
  when (state === sMmAW) {
    when (io.mem.resp.valid && io.mem.resp.bits.tag === 1.U) {
      aReg  := rdData
      state := sMmB
    }
  }
  when (state === sMmB) {
    askRead(a4(dB, kReg * dN + nReg), 2)
    when (io.mem.req.fire()) { state := sMmBW }
  }
  when (state === sMmBW) {
    when (io.mem.resp.valid && io.mem.resp.bits.tag === 2.U) {
      bReg  := rdData
      state := sMmMul
    }
  }
  when (state === sMmMul) {
    pReg  := mulOut
    state := sMmAcc
  }
  when (state === sMmAcc) {
    accReg := addOut
    when (kReg + 1.U === dK) {
      state := sMmSt
    }.otherwise {
      kReg  := kReg + 1.U
      state := sMmA
    }
  }
  when (state === sMmSt) {
    askWrite(a4(dOut, mReg * dN + nReg), accReg)
    when (io.mem.req.fire()) {
      when (nReg + 1.U === dN) {
        nReg := 0.U
        when (mReg + 1.U === dM) {
          state := sResp
        }.otherwise {
          mReg  := mReg + 1.U
          state := sMmInit
        }
      }.otherwise {
        nReg  := nReg + 1.U
        state := sMmInit
      }
    }
  }

  // ---- response ------------------------------------------------------------
  io.resp.valid     := (state === sResp) && wantResp
  io.resp.bits.rd   := rdReg
  io.resp.bits.data := 0.U
  when (state === sResp) {
    when (!wantResp || io.resp.ready) { state := sIdle }
  }

  io.busy      := (state =/= sIdle)
  io.interrupt := false.B

  // ---- memory request interface -------------------------------------------
  io.mem.req.valid       := reqV
  io.mem.req.bits.addr   := reqAddr
  io.mem.req.bits.tag    := reqTag
  io.mem.req.bits.cmd    := reqCmd
  io.mem.req.bits.size   := reqSize
  io.mem.req.bits.signed := false.B
  io.mem.req.bits.data   := reqData
  io.mem.req.bits.mask   := reqMask
  io.mem.req.bits.phys   := false.B
  io.mem.req.bits.no_alloc := false.B
  io.mem.req.bits.no_xcpt  := false.B
  io.mem.req.bits.dprv   := dprvReg
  io.mem.req.bits.dv     := dvReg
  io.mem.req.bits.idx.foreach(_ := reqAddr)

  io.mem.s1_kill      := false.B
  io.mem.s1_data.data := reqData
  io.mem.s1_data.mask := reqMask
  io.mem.s2_kill      := false.B

  // unused FPU ports (usesFPU = false)
  io.fpu_req.valid  := false.B
  io.fpu_req.bits   := DontCare
  io.fpu_resp.ready := false.B
}

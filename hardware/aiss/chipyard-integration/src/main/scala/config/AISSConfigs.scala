package chipyard

import freechips.rocketchip.config.{Config, Parameters}
import freechips.rocketchip.diplomacy.LazyModule
import freechips.rocketchip.tile.{BuildRoCC, OpcodeSet}

import chipyard.aiss.AISSAccelerator

// Attach the AISS AI-instruction accelerator to every Rocket tile.  The
// accelerator lives in custom-0 (opcode 0x0B) and is issued as a RoCC
// command carrying a pointer to a 6-word descriptor in rs1 plus the
// operation selector in rs2.
class WithAISS extends Config((site, here, up) => {
  case BuildRoCC => up(BuildRoCC, site) ++ Seq(
    (p: Parameters) => {
      val aiss = LazyModule(new AISSAccelerator(OpcodeSet.custom0)(p))
      aiss
    })
})

class AISSRocketConfig extends Config(
  new WithAISS ++
  new freechips.rocketchip.subsystem.WithNBigCores(1) ++
  new chipyard.config.AbstractConfig)

// See LICENSE.SiFive for license details.

package freechips.rocketchip.system

import freechips.rocketchip.config.{Config, Parameters}
import freechips.rocketchip.diplomacy.LazyModule
import freechips.rocketchip.tile.{BuildRoCC, OpcodeSet}

import freechips.rocketchip.aiss.AISSAccelerator

/** Attach the AISS AI-instruction accelerator to every Rocket tile.
  *
  * The accelerator lives in custom-0 (opcode 0x0B).  A RoCC command carries
  * a pointer to a 6-word descriptor in rs1 and the operation selector in rs2.
  */
class WithAISS extends Config((site, here, up) => {
  case BuildRoCC => up(BuildRoCC, site) ++ Seq(
    (p: Parameters) => {
      val aiss = LazyModule(new AISSAccelerator(OpcodeSet.custom0)(p))
      aiss
    })
})

class AISSRocketConfig extends Config(new WithAISS ++ new DefaultConfig)

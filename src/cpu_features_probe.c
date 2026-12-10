// Can a user-space program on QNX read the AArch64 ID registers that describe optional CPU features?
//
// ONNX Runtime selects FP16, dot-product and i8mm kernels from CPU feature detection, which it has only for Linux,
// Windows and Apple (onnxruntime/core/common/cpuid_info.cc). The QNX syspage cpuinfo flags have no FP16 or dot-product
// bit. This probe reads the ID registers directly with MRS. If QNX does not allow it, the program stops with an
// illegal instruction at the first read; if it works, it prints the fields that matter for ONNX Runtime.
//
// Build: qcc -Vgcc_ntoaarch64le -o build/cpu_features_probe src/cpu_features_probe.c
#include <stdint.h>
#include <stdio.h>

static uint64_t read_pfr0(void) {
  uint64_t v;
  __asm__ volatile("mrs %0, ID_AA64PFR0_EL1" : "=r"(v));
  return v;
}

static uint64_t read_isar0(void) {
  uint64_t v;
  __asm__ volatile("mrs %0, ID_AA64ISAR0_EL1" : "=r"(v));
  return v;
}

static uint64_t read_isar1(void) {
  uint64_t v;
  __asm__ volatile("mrs %0, ID_AA64ISAR1_EL1" : "=r"(v));
  return v;
}

static unsigned field(uint64_t reg, unsigned shift) { return (unsigned)((reg >> shift) & 0xf); }

int main(void) {
  printf("reading ID_AA64PFR0_EL1 ...\n");
  fflush(stdout);
  const uint64_t pfr0 = read_pfr0();
  const uint64_t isar0 = read_isar0();
  const uint64_t isar1 = read_isar1();
  printf("ID_AA64PFR0_EL1  = 0x%016llx\n", (unsigned long long)pfr0);
  printf("ID_AA64ISAR0_EL1 = 0x%016llx\n", (unsigned long long)isar0);
  printf("ID_AA64ISAR1_EL1 = 0x%016llx\n", (unsigned long long)isar1);
  // Field meanings from the Arm Architecture Reference Manual:
  // PFR0.FP [19:16] and PFR0.AdvSIMD [23:20]: 0 = no half precision, 1 = includes half-precision arithmetic, 0xf = none
  // ISAR0.DP [47:44]: 1 = SDOT/UDOT; ISAR1.I8MM [55:52]: 1 = int8 matrix multiply; ISAR1.BF16 [47:44]: >= 1 = BF16
  const unsigned fp = field(pfr0, 16), simd = field(pfr0, 20);
  printf("FP field %u, AdvSIMD field %u -> FP16 arithmetic: %s\n", fp, simd, (fp == 1 && simd == 1) ? "yes" : "no");
  printf("DP field %u -> dot product: %s\n", field(isar0, 44), field(isar0, 44) >= 1 ? "yes" : "no");
  printf("I8MM field %u -> i8mm: %s\n", field(isar1, 52), field(isar1, 52) >= 1 ? "yes" : "no");
  printf("BF16 field %u -> bf16: %s\n", field(isar1, 44), field(isar1, 44) >= 1 ? "yes" : "no");
  return 0;
}

#include <stdint.h>
#include <stdio.h>

static volatile float A[16] __attribute__((aligned(16))) = {
  1.0f, -2.0f, 3.0f, -4.0f, 5.0f, -6.0f, 7.0f, -8.0f,
  0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f
};
static volatile float B[16] __attribute__((aligned(16))) = {
  10.0f, 20.0f, 30.0f, 40.0f, 50.0f, 60.0f, 70.0f, 80.0f,
  0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f, 0.0f
};
static volatile float OUT[16] __attribute__((aligned(16)));

typedef struct __attribute__((aligned(8))) {
  uint64_t a;
  uint64_t b;
  uint64_t out;
  uint64_t n;
  uint64_t k;
  uint64_t n2;
} desc_t;

static volatile desc_t D;

static void aiss_op(uint64_t op)
{
  uint64_t desc = (uint64_t)(uintptr_t)&D;
  asm volatile("fence" ::: "memory");
  switch (op) {
    case 0: asm volatile(".insn r 0x0b, 0, 0x0a, x0, %0, x0" :: "r"(desc) : "memory"); break;
    case 1: asm volatile(".insn r 0x0b, 1, 0x0a, x0, %0, x0" :: "r"(desc) : "memory"); break;
    case 2: asm volatile(".insn r 0x0b, 2, 0x0a, x0, %0, x0" :: "r"(desc) : "memory"); break;
    case 3: asm volatile(".insn r 0x0b, 3, 0x0a, x0, %0, x0" :: "r"(desc) : "memory"); break;
  }
  asm volatile("fence" ::: "memory");
}

static int bit_eq(float got, int want)
{
  union { float f; uint32_t u; } g, e;
  g.f = got;
  e.f = (float)want;
  return g.u == e.u;
}

static int bit_eqf(float got, float want)
{
  union { float f; uint32_t u; } g, e;
  g.f = got;
  e.f = want;
  return g.u == e.u;
}

static int bits_eq(float got, uint32_t want)
{
  union { float f; uint32_t u; } g;
  g.f = got;
  return g.u == want;
}

static void set_desc(uint64_t n, uint64_t k, uint64_t n2)
{
  D.a = (uint64_t)(uintptr_t)A;
  D.b = (uint64_t)(uintptr_t)B;
  D.out = (uint64_t)(uintptr_t)OUT;
  D.n = n;
  D.k = k;
  D.n2 = n2;
}

#define CHECK(op, n, exp, code)                 \
  do {                                          \
    int j;                                      \
    aiss_op(op);                                \
    for (j = 0; j < (n); j++)                   \
      if (!bit_eq(OUT[j], (exp)[j])) {          \
        printf("AISS FAIL op=%d lane=%d got=%x\n", (int)(op), j, \
               ((union { float f; uint32_t u; }){ .f = OUT[j] }).u); \
        return (code);                          \
      }                                         \
  } while (0)

int main(void)
{
  static const int add_exp[8] = {11, 18, 33, 36, 55, 54, 77, 72};
  static const int mul_exp[8] = {10, -40, 90, -160, 250, -360, 490, -640};
  static const int relu_exp[8] = {1, 0, 3, 0, 5, 0, 7, 0};
  static const int mm_exp[4] = {22, 28, 49, 64};

  set_desc(8, 0, 0);
  CHECK(0, 8, add_exp, 1);
  CHECK(2, 8, mul_exp, 2);
  CHECK(1, 8, relu_exp, 3);

  A[0] = 1.0f; A[1] = 2.0f; A[2] = 3.0f;
  A[3] = 4.0f; A[4] = 5.0f; A[5] = 6.0f;
  B[0] = 1.0f; B[1] = 2.0f;
  B[2] = 3.0f; B[3] = 4.0f;
  B[4] = 5.0f; B[5] = 6.0f;

  set_desc(2, 3, 2);
  CHECK(3, 4, mm_exp, 4);

  A[0] = 1.5f; B[0] = 2.25f;
  set_desc(1, 0, 0);
  aiss_op(0);
  if (!bit_eqf(OUT[0], 3.75f)) return 5;
  aiss_op(2);
  if (!bit_eqf(OUT[0], 3.375f)) return 6;

  ((volatile uint32_t *)(void *)A)[0] = 0x80000000u;
  ((volatile uint32_t *)(void *)A)[1] = 0x7fc00000u;
  ((volatile uint32_t *)(void *)A)[2] = 0xbf800000u;
  ((volatile uint32_t *)(void *)A)[3] = 0x7f800000u;
  set_desc(4, 0, 0);
  aiss_op(1);
  if (!bits_eq(OUT[0], 0u) || !bits_eq(OUT[1], 0u) ||
      !bits_eq(OUT[2], 0u) || !bits_eq(OUT[3], 0x7f800000u))
    return 7;

  A[0] = 1.5f; A[1] = -2.25f;
  B[0] = 2.5f; B[1] = 0.5f;
  set_desc(1, 2, 1);
  aiss_op(3);
  {
    volatile float p0 = 1.5f * 2.5f;
    volatile float p1 = -2.25f * 0.5f;
    volatile float e = p0 + p1;
    if (!bit_eqf(OUT[0], e)) return 8;
  }

  printf("AISS PASS\n");
  return 0;
}

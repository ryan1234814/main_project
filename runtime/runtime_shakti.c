/* runtime_shakti.c — print/exit shim for running the shared AISS demos on
 * Shakti-C.  The demo/unit drivers call print_str/print_int/print_float/
 * exit_sim; this file implements them on top of Shakti's UART-backed
 * putchar/printf from benchmarks/common/syscalls.c.
 */
#include <stdint.h>

extern int putchar(int);
extern int printf(const char *, ...);
extern void exit(void) __attribute__((noreturn));

void print_str(const char *s)
{
    while (*s)
        putchar((unsigned char)*s++);
}

void print_int(long v)
{
    printf("%ld", v);
}

/* Keep the exact d.ddd formatting used by runtime.c so the rvss oracle strings
 * and the Shakti UART log are directly comparable. */
void print_float(float f)
{
    long whole = (long)f;
    long frac = (long)((f - (float)whole) * 1000.0f);
    if (frac < 0)
        frac = -frac;
    print_int(whole);
    print_str(".");
    print_int(frac);
}

void exit_sim(int code)
{
    (void)code;
    exit();
    for (;;) { }
}

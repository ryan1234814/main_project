    .section .text.init
    .globl _start
_start:
    la gp, __global_pointer$
    la sp, _stack_top
    csrr t0, mstatus
    li t1, 0x2000
    or t0, t0, t1
    csrw mstatus, t0
    csrwi fcsr, 0
    call main

    la t0, tohost
    la t1, syscall_args
    li t2, 93
    sd t2, 0(t1)
    sd a0, 8(t1)
    sd t1, 0(t0)
1:  j 1b

    .section .data
    .align 3
    .globl tohost
tohost:
    .dword 0
    .dword 0
    .globl fromhost
fromhost:
    .dword 0
    .dword 0
    .align 3
    .globl syscall_args
syscall_args:
    .dword 0, 0, 0, 0, 0, 0, 0, 0

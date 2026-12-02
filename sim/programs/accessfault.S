    .section .text

// Access-fault cases for the bus-error path. All three entry points touch
// 0x4000_0000, an address that no device in this SoC answers. Before the bus
// error was routed back to the requester such an access simply hung waiting for
// an acknowledgement that never came; now the core turns the refusal into a
// precise access fault: cause 7 for a store, 5 for a load and 1 for a fetch,
// with mepc on the offending instruction and mtval on the bad address.

    .globl ACCESS_STORE
ACCESS_STORE:
    lui  t0, 0x40000
    addi t1, zero, 1
    .globl ACCESS_STORE_AT
ACCESS_STORE_AT:
    sw   t1, 0(t0)
    j    ACCESS_STORE

    .globl ACCESS_LOAD
ACCESS_LOAD:
    lui  t0, 0x40000
    .globl ACCESS_LOAD_AT
ACCESS_LOAD_AT:
    lw   t1, 0(t0)
    j    ACCESS_LOAD

    .globl ACCESS_FETCH
ACCESS_FETCH:
    lui  t0, 0x40000
    .globl ACCESS_FETCH_AT
ACCESS_FETCH_AT:
    jr   t0
    j    ACCESS_FETCH

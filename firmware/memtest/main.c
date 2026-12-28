// console of the DDR3 memory test: dilo reads commands from the UART, starts the test engine and tests with its own loads and stores

#include "dilo.h"
#include "memtest.h"

// clocks per bit, 115200 baud at 100 MHz
#ifndef UART_CLOCKS
#define UART_CLOCKS 868u
#endif

#define DQS 32
#define TAPS 32
#define PEAK_MB_S 3200u
#define FAR_MB_S 2560u // 32 bytes per clock of 80 MHz

// ---- console

static void put_char(char c)
{
    if (c == '\n')
        put_char('\r');
    while (!(UART->status & UART_TXREADY))
        ;
    UART->txdata = (uint8_t)c;
}

static void print(const char *text)
{
    while (*text)
        put_char(*text++);
}

static int key_pressed(void)
{
    return (UART->status & UART_RXVALID) != 0;
}

static char get_char(void)
{
    while (!key_pressed())
        ;
    return (char)UART->rxdata;
}

static void print_padded(const char *text, int width)
{
    for (; *text; width--)
        put_char(*text++);
    while (width-- > 0)
        put_char(' ');
}

static void print_hex(uint32_t value, int digits)
{
    while (digits--)
        put_char("0123456789abcdef"[(value >> (4 * digits)) & 15]);
}

static void print_dec(uint32_t value, int width)
{
    char text[10];
    int n = 0;
    do {
        text[n++] = (char)('0' + value % 10);
        value /= 10;
    } while (value);
    while (width-- > n)
        put_char(' ');
    while (n)
        put_char(text[--n]);
}

static void print_size(uint32_t bytes)
{
    if (bytes && !(bytes & 0xfffff)) {
        print_dec(bytes >> 20, 0);
        print(" MB");
    } else if (bytes && !(bytes & 0x3ff)) {
        print_dec(bytes >> 10, 0);
        print(" kB");
    } else {
        print_dec(bytes, 0);
        print(" bytes");
    }
}

static void read_line(char *line, int size)
{
    int n = 0;
    for (;;) {
        char c = get_char();
        if (c == '\r' || c == '\n') {
            put_char('\n');
            line[n] = 0;
            return;
        }
        if ((c == '\b' || c == 0x7f) && n) {
            n--;
            print("\b \b");
        } else if (c >= ' ' && c < 0x7f && n < size - 1) {
            line[n++] = c;
            put_char(c);
        }
    }
}

// next number of the line, decimal or 0x..., with k, m or g for powers of 1024; the value stays when there is none
static int parse_number(const char **line, uint32_t *value)
{
    const char *p = *line;
    uint32_t base = 10, x = 0;
    int digits = 0;
    while (*p == ' ')
        p++;
    if (p[0] == '0' && (p[1] | 32) == 'x') {
        base = 16;
        p += 2;
    }
    for (;; p++, digits++) {
        uint32_t digit = (uint32_t)(*p | 32);
        digit = digit >= 'a' ? digit - 'a' + 10 : (uint32_t)(*p - '0');
        if (digit >= base)
            break;
        x = x * base + digit;
    }
    if (!digits)
        return 0;
    char unit = (char)(*p | 32);
    int shift = unit == 'k' ? 10 : unit == 'm' ? 20 : unit == 'g' ? 30 : 0;
    *value = x << shift;
    *line = shift ? p + 1 : p;
    return 1;
}

// ---- access faults, the bus answers with an error while the memory is not trained

static volatile uint32_t faults;

__attribute__((interrupt("machine"), aligned(4))) static void trap_handler(void)
{
    faults++;
    csr_write(mepc, csr_read(mepc) + 4);
}

static int no_faults(void)
{
    if (!faults)
        return 1;
    print("access fault\n");
    return 0;
}

// ---- training

static uint32_t wait_training(void)
{
    uint32_t status;
    do
        status = DDR->status;
    while (!(status & (DDR_DONE | DDR_FAILED)));
    return status;
}

static int trained(void)
{
    if (wait_training() & DDR_DONE)
        return 1;
    print("the training failed, see s\n");
    return 0;
}

static void show_status(void)
{
    static const char *const stages[] = { "power-up", "eye", "write", "align", "read", "done", "?", "?" };
    uint32_t status = wait_training();
    print("training  ");
    print(status & DDR_DONE ? "ok" : "FAILED in stage ");
    if (!(status & DDR_DONE)) {
        print(stages[(status >> 4) & 7]);
        print(", bad lanes ");
        print_hex((status >> 16) & 15, 1);
    }
    print("\nlatency   ");
    print_dec((status >> 8) & 15, 0);
    print(" clocks, late lanes ");
    print_hex((status >> 24) & 15, 1);
    print("\nmemory    ");
    print_size(MEMORY_BYTES);
    print(" at 0x");
    print_hex((uint32_t)MEMORY, 8);
    print(", 32 bit DDR3L-800, peak ");
    print_dec(PEAK_MB_S, 0);
    print(" MB/s\n");
}

// one column per delay step of 78 ps, # reads well, O is the step in use
static void show_eye(void)
{
    uint32_t eye[2][TAPS];
    for (int tap = 0; tap < TAPS; tap++) {
        eye[0][tap] = DDR->eye[0][tap];
        eye[1][tap] = DDR->eye[1][tap];
    }
    for (int dq = 0; dq < DQS; dq++) {
        int used = (int)DDR->tap[dq], good = 0;
        const uint32_t *row = eye[(eye[1][used] >> dq) & 1];
        print("DQ");
        print_dec((uint32_t)dq, 2);
        print("  ");
        for (int tap = 0; tap < TAPS; tap++) {
            int ok = (row[tap] >> dq) & 1;
            good += ok;
            put_char(tap == used ? (ok ? 'O' : '!') : (ok ? '#' : '.'));
        }
        print("  step ");
        print_dec((uint32_t)used, 2);
        print(", ");
        print_dec((uint32_t)good * 78, 4);
        print(" ps\n");
    }
}

static void train_again(uint32_t count)
{
    uint32_t failed = 0;
    for (uint32_t i = 0; i < count; i++) {
        DDR->ctrl = DDR_RESTART;
        failed += (wait_training() & DDR_DONE) == 0;
    }
    print_dec(count, 0);
    print(" trainings, ");
    print_dec(failed, 0);
    print(" failed\n");
    show_status();
}

// ---- tests by the engine at full speed

struct pass {
    const char *name;
    uint32_t kind;
};

// Every pass relies on the ones before it: masked writes leave the masked bytes as they are, and random passes scatter
// over the whole memory whatever the size.
static const struct pass passes[] = {
    { "fill", TEST_WRITE },
    { "check", TEST_READ },
    { "copy", TEST_WRITE | TEST_READ },
    { "masked fill", TEST_WRITE | TEST_MASKED },
    { "check", TEST_READ },
    { "random fill", TEST_WRITE | TEST_RANDOM },
    { "random check", TEST_READ | TEST_RANDOM },
    { "random masked", TEST_WRITE | TEST_RANDOM | TEST_MASKED },
    { "random mixed", TEST_WRITE | TEST_READ | TEST_RANDOM },
    { "check", TEST_READ },
};

static void start_engine(int engine, uint32_t kind, uint32_t seed, uint32_t bursts)
{
    TEST[engine].seed = seed;
    TEST[engine].count = bursts;
    TEST[engine].ctrl = kind;
}

static int engine_busy(int engine)
{
    return (TEST[engine].status & TEST_BUSY) != 0;
}

static uint32_t run_engine(uint32_t kind, uint32_t seed, uint32_t bursts)
{
    start_engine(0, kind, seed, bursts);
    while (engine_busy(0))
        ;
    return TEST[0].wrong;
}

// part * whole / total without an overflow, both counts lose the same low bits
static uint32_t share(uint32_t part, uint32_t whole, uint32_t total)
{
    while (part >> 20) {
        part >>= 1;
        total >>= 1;
    }
    return total ? part * whole / total : 0;
}

static uint32_t show_wrong(int engine, uint32_t memory)
{
    uint32_t wrong = TEST[engine].wrong;
    if (!wrong) {
        print("ok\n");
        return 0;
    }
    print_dec(wrong, 0);
    print(" bursts WRONG, DQs ");
    print_hex(TEST[engine].dqs, 8);
    print(", beats ");
    print_hex(TEST[engine].beats, 2);
    print(", first at 0x");
    print_hex(memory + TEST[engine].first * BURST_BYTES, 8);
    put_char('\n');
    return wrong;
}

static uint32_t run_pass(const struct pass *pass, uint32_t seed, uint32_t bursts)
{
    print("  ");
    print_padded(pass->name, 15);
    run_engine(pass->kind, seed, bursts);
    print_dec(share(bursts, PEAK_MB_S, TEST[0].clocks), 4);
    print(" MB/s  ");
    print_dec(share(bursts, 100, TEST[0].clocks), 3);
    print(" %  ");
    return show_wrong(0, (uint32_t)MEMORY);
}

// all passes with one seed, bit 31 of the seed inverts the data
static uint32_t run_round(uint32_t seed, uint32_t bursts)
{
    uint32_t wrong = 0;
    print("seed ");
    print_hex(seed, 8);
    put_char('\n');
    for (uint32_t i = 0; i < sizeof(passes) / sizeof(passes[0]); i++)
        wrong += run_pass(&passes[i], seed, bursts) != 0;
    return wrong;
}

static void verdict(uint32_t wrong)
{
    print(wrong ? "FAIL\n" : "PASS\n");
}

static uint32_t seed = 0x01234567;

static void test_engine(uint32_t bytes)
{
    uint32_t bursts = bytes / BURST_BYTES;
    print_size(bytes);
    print(" per pass\n");
    uint32_t wrong = run_round(seed, bursts);
    wrong += run_round(seed ^ 0x80000000u, bursts);
    // the checker must see every burst of another content
    uint32_t control = bursts < 1000 ? bursts : 1000;
    if (run_engine(TEST_READ, seed ^ 0x80000001u, control) != control) {
        print("the checker misses errors\n");
        wrong++;
    }
    seed += 0x01234567;
    verdict(wrong);
}

static void test_loop(uint32_t bytes)
{
    uint32_t rounds = 0, wrong = 0;
    print("until a key is pressed\n");
    do {
        wrong += run_round(seed, bytes / BURST_BYTES);
        seed = (seed + 0x01234567) ^ 0x80000000u;
        rounds++;
        print("rounds ");
        print_dec(rounds, 0);
        print(", passes with errors ");
        print_dec(wrong, 0);
        put_char('\n');
    } while (!key_pressed());
    get_char();
    verdict(wrong);
}

// ---- tests by the core with single words and bytes

static uint32_t report(const char *name, uint32_t address, uint32_t want, uint32_t got)
{
    print(name);
    print(" WRONG at 0x");
    print_hex(address, 8);
    print(": ");
    print_hex(got, 8);
    print(" instead of ");
    print_hex(want, 8);
    put_char('\n');
    return 1;
}

static uint32_t core_data_bus(void)
{
    for (uint32_t bit = 1; bit; bit <<= 1) {
        MEMORY[0] = bit;
        MEMORY[1] = ~bit;
        if (MEMORY[0] != bit)
            return report("data bus", (uint32_t)&MEMORY[0], bit, MEMORY[0]);
        if (MEMORY[1] != ~bit)
            return report("data bus", (uint32_t)&MEMORY[1], ~bit, MEMORY[1]);
    }
    return 0;
}

// a word per address bit, two bits that are one would overwrite each other
static uint32_t core_address_bus(void)
{
    MEMORY[0] = 0xa5a5a5a5u;
    for (uint32_t offset = 4; offset < MEMORY_BYTES; offset <<= 1)
        MEMORY[offset / 4] = offset;
    if (MEMORY[0] != 0xa5a5a5a5u)
        return report("address bus", (uint32_t)MEMORY, 0xa5a5a5a5u, MEMORY[0]);
    for (uint32_t offset = 4; offset < MEMORY_BYTES; offset <<= 1)
        if (MEMORY[offset / 4] != offset)
            return report("address bus", (uint32_t)MEMORY + offset, offset, MEMORY[offset / 4]);
    return 0;
}

// a byte write must leave the rest of the burst alone
static uint32_t core_bytes(void)
{
    volatile uint8_t *bytes = (volatile uint8_t *)MEMORY;
    for (uint32_t i = 0; i < BURST_BYTES / 4; i++)
        MEMORY[i] = 0;
    for (uint32_t i = 0; i < BURST_BYTES; i++) {
        bytes[i] = (uint8_t)(0xc0 + i);
        for (uint32_t k = 0; k < BURST_BYTES; k++) {
            uint8_t want = k <= i ? (uint8_t)(0xc0 + k) : 0;
            if (bytes[k] != want)
                return report("byte writes", (uint32_t)&bytes[k], want, bytes[k]);
        }
    }
    return 0;
}

static uint32_t core_words(uint32_t bytes)
{
    for (uint32_t i = 0; i < bytes / 4; i++)
        MEMORY[i] = i ^ seed;
    for (uint32_t i = 0; i < bytes / 4; i++) {
        uint32_t got = MEMORY[i];
        if (got != (i ^ seed))
            return report("words", (uint32_t)&MEMORY[i], i ^ seed, got);
    }
    return 0;
}

static uint32_t core_step(const char *name, uint32_t wrong)
{
    if (!wrong) {
        print("  ");
        print_padded(name, 15);
        print("ok\n");
    }
    return wrong;
}

static void test_core(uint32_t bytes)
{
    uint32_t wrong = core_step("data bus", core_data_bus());
    wrong += core_step("address bus", core_address_bus());
    wrong += core_step("byte writes", core_bytes());
    wrong += core_step("words", core_words(bytes));
    verdict(wrong + !no_faults());
}

// ---- all ports at once

struct port_pass {
    const char *name;
    uint32_t near; // engine 0, addresses in a row
    uint32_t far;  // engine 1, over the whole upper half when random
};

static const struct port_pass port_passes[] = {
    { "fill, fill", TEST_WRITE, TEST_WRITE },
    { "check, check", TEST_READ, TEST_READ },
    { "check, random fill", TEST_READ, TEST_WRITE | TEST_RANDOM },
    { "copy, random check", TEST_WRITE | TEST_READ, TEST_READ | TEST_RANDOM },
    { "masked, mixed", TEST_WRITE | TEST_MASKED, TEST_WRITE | TEST_READ | TEST_RANDOM },
    { "check, check", TEST_READ, TEST_READ },
};

// Engine 0 in the first quarter, the core with single words in the second and engine 1 in the upper half.
static void test_ports(uint32_t bytes)
{
    volatile uint32_t *words = MEMORY + MEMORY_BYTES / 16;
    uint32_t bursts = bytes / BURST_BYTES, wrong = 0, x = seed;
    print_size(bytes);
    print(" per engine, MB/s of engine 0 at 100 MHz, engine 1 at 80 MHz, data bus\n");
    for (uint32_t i = 0; i < sizeof(port_passes) / sizeof(port_passes[0]); i++) {
        const struct port_pass *pass = &port_passes[i];
        uint32_t checked = 0, bad = 0;
        print("  ");
        print_padded(pass->name, 20);
        start_engine(1, pass->far, ~seed, bursts);
        start_engine(0, pass->near, seed, bursts);
        uint32_t clocks = DDR->clocks, used = DDR->reads + DDR->writes;
        do {
            volatile uint32_t *word = &words[(x >> 8) & 0xffff];
            *word = x;
            bad += *word != x;
            x = (x << 5) + x + 0x3039;
            checked++;
        } while (engine_busy(0) && engine_busy(1));
        used = DDR->reads + DDR->writes - used;
        clocks = DDR->clocks - clocks;
        while (engine_busy(0) || engine_busy(1))
            ;
        print_dec(share(bursts, PEAK_MB_S, TEST[0].clocks), 4);
        print_dec(share(bursts, FAR_MB_S, TEST[1].clocks), 6);
        print_dec(share(used, 100, clocks), 5);
        print(" %  core ");
        print_dec(checked, 0);
        print(" words ");
        if (bad) {
            print_dec(bad, 0);
            print(" WRONG ");
        }
        if (TEST[0].wrong)
            print("engine 0 ");
        uint32_t errors = TEST[0].wrong ? show_wrong(0, (uint32_t)MEMORY) : 0;
        if (TEST[1].wrong)
            print("engine 1 ");
        errors += TEST[1].wrong ? show_wrong(1, (uint32_t)MEMORY + MEMORY_BYTES / 2) : 0;
        if (!errors && !bad)
            print("ok\n");
        else if (!errors)
            put_char('\n');
        wrong += errors || bad;
    }
    seed += 0x01234567;
    verdict(wrong + !no_faults());
}

// ---- commands

static void dump(uint32_t address, uint32_t words)
{
    address &= ~3u;
    for (uint32_t i = 0; i < words; i++, address += 4) {
        if (!(i & 7)) {
            print_hex(address, 8);
            put_char(':');
        }
        put_char(' ');
        uint32_t value = *(volatile uint32_t *)address;
        if (!no_faults())
            return;
        print_hex(value, 8);
        if ((i & 7) == 7 || i == words - 1)
            put_char('\n');
    }
}

static void help(void)
{
    print("  t [size]           test at full speed, whole memory without a size (64k, 16m)\n"
          "  l [size]           the same until a key is pressed\n"
          "  c [size]           test with loads and stores of the core, 1m without a size\n"
          "  p [size]           both engines and the core at once, 256m without a size\n"
          "  s                  training status\n"
          "  e                  read eye of every DQ\n"
          "  r [count]          train again\n"
          "  d address [words]  dump, the memory starts at 0x80000000\n"
          "  w address value    write a word\n");
}

// whole bursts, at least one and not more than there is
static uint32_t limit(uint32_t bytes)
{
    bytes &= ~(BURST_BYTES - 1);
    if (!bytes)
        return BURST_BYTES;
    return bytes > MEMORY_BYTES ? MEMORY_BYTES : bytes;
}

static void command(const char *line)
{
    uint32_t a = 0, b = 0;
    while (*line == ' ')
        line++;
    char c = *line ? *line++ : 0;
    int numbers = parse_number(&line, &a);
    numbers += numbers && parse_number(&line, &b);
    faults = 0;
    switch (c) {
    case 0:
        break;
    case 't':
        if (trained())
            test_engine(limit(numbers ? a : MEMORY_BYTES));
        break;
    case 'l':
        if (trained())
            test_loop(limit(numbers ? a : MEMORY_BYTES));
        break;
    case 'c':
        if (trained())
            test_core(limit(numbers ? a : 0x100000));
        break;
    case 'p':
        if (trained()) {
            a = limit(numbers ? a : MEMORY_BYTES / 4);
            test_ports(a > MEMORY_BYTES / 4 ? MEMORY_BYTES / 4 : a);
        }
        break;
    case 's':
        show_status();
        break;
    case 'e':
        wait_training();
        show_eye();
        break;
    case 'r':
        train_again(numbers ? a : 1);
        break;
    case 'd':
        if (numbers) {
            dump(a, numbers > 1 ? b : 8);
            break;
        }
        // fall through
    case 'w':
        if (c == 'w' && numbers > 1) {
            *(volatile uint32_t *)(a & ~3u) = b;
            no_faults();
            break;
        }
        // fall through
    default:
        help();
    }
}

int main(void)
{
    char line[64];
    csr_write(mtvec, trap_handler);
    UART->baud = UART_CLOCKS;
    UART->ctrl = UART_ENABLE;
    print("\n\nPA200T DDR3 memory test, dilo at 100 MHz\n");
    if (DDR->id != DDR_ID)
        print("the DDR3 registers do not answer\n");
    show_status();
    print("h for help\n");
    for (;;) {
        print("> ");
        read_line(line, sizeof(line));
        command(line);
    }
}

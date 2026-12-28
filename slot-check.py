# GPL-3.0. Differential check for iDream saved mapping filters only.
from pathlib import Path
src=Path('Earlier/core')
trial=Path('Current/core')
def between(t,x,y):
    a=t.index(x)
    return t[a:t.index(y,a)]
cpu=(src/'cpu.h').read_text()
machine=(trial/'machine.h').read_text()
p=r'''
#include <stdint.h>
#include <stdlib.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
static double stamp(void){struct timespec t; clock_gettime(CLOCK_MONOTONIC_RAW,&t); return t.tv_sec*1e9+t.tv_nsec;}
#define HV_K_GROUPS 0
#define HV_WALK_ANY 0
static int hv_knob[1],hv_tlb_tmajor;
#define PAGE_MASK 16383ull
#define HV_USER_FILLS 2048
#define HV_TLB_SIZE 16384u
'''+between(cpu,'typedef struct HvTlbEntry {','#define HV_TLB_BITS')+between(machine,'#define HV_STASHES','typedef struct HvPerCpu {')+r'''
typedef struct { HvTlbStash stash[HV_STASHES]; uint64_t stash_clock; } HvPerCpu;
typedef struct { uint64_t watch_va,watch_pa,stats_interval; struct {unsigned tlb_flushes,stash_saves,stash_stale,stash_hits,stash_entries;} stats;} HvMachine;
typedef struct { HvMachine *m; HvPerCpu *pc_state; unsigned nuser_fills; uint16_t user_fills[HV_USER_FILLS]; HvTlbEntry tlb[65536];} HvCpu;
typedef struct {int readonly; uint8_t *host,*code_pages;} HvRam;
#define current_asid(cpu) 1
#define hv_tlb_flush_user(c) abort()
#define hv_tlb_ent(c,i,t) ((c)->tlb+(i)*4+(t))
#define walk_begin(c,e) (void)0
#define walk_end(c) (void)0
#define ram_of_host(m,h) NULL
#define write_hint(...) (void)0
'''
def version(t,name):
    s=between(t,'/* Each live TLB entry occupies' if 'stash_slot_shift' in t else 'static void stash_drop_va(HvPerCpu *p, uint64_t va, int asid) {','void hv_tlb_stash_drop(')
    i=t.index('int user_entry(')
    s+=t[t.rindex('static ',0,i):t.index('static HvRam *ram_of_host(',i)]
    i=t.index('void hv_tlb_switch_user(')
    s+=t[i:t.index('    walk_end(cpu);\n}',i)+len('    walk_end(cpu);\n}')]+'\n'
    for func in ('user_entry','stash_drop_va','stash_drop_range','hv_tlb_switch_user'):s=s.replace(func,func+'_'+name)
    return s
p+=version((src/'mmu.c').read_text(),'old')+version((trial/'mmu.c').read_text(),'new')
p+=r'''
static HvMachine m;static HvPerCpu per[2];static HvCpu cpu[2];
static HvTlbEntry entry[2][8][1024];static uint16_t slot[2][8][1024];
static uint64_t seed=0x91232a8caULL;
static uint64_t r64(void) {seed^=seed<<13;seed^=seed>>7;seed^=seed<<17;return seed;}
static void setup(void) {
  for(int q=0;q<2;q++) {
    memset(&per[q],0,sizeof(HvPerCpu));
    memset(cpu[q].tlb,0x80,sizeof cpu[q].tlb);
    cpu[q].nuser_fills=0;
    cpu[q].m=&m;cpu[q].pc_state=per+q;
    for(int j=0;j<8;j++) {per[q].stash[j].slot=slot[q][j];per[q].stash[j].ent=entry[q][j];}
  }
}
static void fill(HvCpu *c,int count, uint64_t start,int spread,int layout,int mix) {
    hv_tlb_tmajor=layout;
    c->nuser_fills=count;
    for(int j=0;j<count;j++) {
        uint64_t va=start+(uint64_t)j*spread*16384;
        unsigned s=(unsigned)((va>>14)&16383);
        unsigned idx=layout?s+16384*(j%3):s*4+j%3;
        c->user_fills[j]=(uint16_t)idx;
        int64_t delta=(int64_t)(va^0xfa074000ull);
        HvTlbEntry *e=c->tlb+idx;memset(e,0x80,sizeof *e);
        e->addend=delta;
        switch (mix ? j%8 : 0) {
        case 1:e->write_tag=va-15;break;
        case 2:e->exec_tag=hv_exec_key(va,delta);break;
        case 3:e->write_tag=va-15;e->exec_tag=hv_exec_key(va,delta);break;
        case 4:break;
        case 5:e->read_tag=(va|1ull<<55)-15; break;
        default:e->read_tag=va-15; break;
        }
    }
}
static void check(void){
  for(int i=0;i<8;i++) {
    HvTlbStash *a=&per[0].stash[i],*b=&per[1].stash[i];
    assert(a->ttbr0==b->ttbr0 && a->n==b->n && a->n<=1024);
    assert(!memcmp(a->ent,b->ent,a->n*sizeof(HvTlbEntry)));
    assert(!memcmp(a->slot,b->slot,a->n*sizeof(uint16_t)));
  }
}
static void compare(int count) {
    uint64_t base[8];
    setup();
    for(int j=0;j<count;j++) {
        uint64_t u=(j&7)+1;
        int n=(j%17==0)?1024:(j%17==1)?15:(j%17==2)?16:(j%17==3)?0:(j%17==4)?1025:r64()%1025;
        int stride=(r64()&127)|1;
        uint64_t start=r64() & 0xff7fffffffffc000ull;
        if(j%19==0)start=0x7ffffffffe0000ull;
        base[j&7]=start;
        hv_knob[0]=j%9==0 ? 3 : 7;
        for(int q=0;q<2;q++)fill(&cpu[q],n,start,stride,j&1,j%2);
        hv_tlb_switch_user_old(cpu,(u<<48)|1,0xabcd);
        hv_tlb_switch_user_new(cpu+1,(u<<48)|1,0xabcd);
        for (int t=0;t<8;t++) {
            int a=t%2?-1:(int)u;
            uint64_t b=t==0?base[j&7]:t%2?base[j&7]+(r64()%((unsigned)n+1))*stride*16384:base[r64()%((j<7?j:7)+1)];
            b^=r64()&0xff00000000000000ull;
            if (t%2) {stash_drop_va_old(&per[0],b,a);stash_drop_va_new(&per[1],b,a);}
            else {
                uint64_t len=t==0?1:t==2?2:(r64()&1023);
                stash_drop_range_old(&per[0],b,len,a);
                stash_drop_range_new(&per[1],b,len,a);
            }
            check();
        }
        if(j%29==28){
            hv_tlb_switch_user_old(cpu,0,(u<<48)|1);
            hv_tlb_switch_user_new(cpu+1,0,(u<<48)|1);
            check();
            assert(cpu[0].nuser_fills==cpu[1].nuser_fills);
            for(unsigned q=0;q<cpu[0].nuser_fills;q++){
                unsigned off=cpu[0].user_fills[q];
                assert(off==cpu[1].user_fills[q]);
                assert(!memcmp(cpu[0].tlb+off,cpu[1].tlb+off,sizeof(HvTlbEntry)));
            }
            setup();
        }
    }
    printf("PASS %d switch cases with %d invalidations and exact stash comparisons\n",count,count*8);
}
static int cmp(const void *a,const void *b){double x=*(const double*)a,y=*(const double*)b;return (x>y)-(x<y);}
static void perf(int n,int stride,int kind) {
    hv_knob[0]=7;
    setup();
    for(int a=1;a<=8;a++){
        for(int q=0;q<2;q++)fill(&cpu[q],n,0x100000000ull,stride,1,0);
        hv_tlb_switch_user_old(cpu,((uint64_t)a<<48)|1,0xabcd);
        hv_tlb_switch_user_new(cpu+1,((uint64_t)a<<48)|1,0xabcd);
    }
    double samples[2][11];int reps=65536/(n/8+1);
    for(int r=0;r<11;r++)for(int turn=0;turn<2;turn++) {
        int q=(r+turn)&1;
        double start=stamp();
        for(int t=0;t<reps;t++) {
            uint64_t base=0x100000000ull+((uint64_t)((199*t)&16383)<<14);
            if(kind==0) {
                if (q) stash_drop_va_new(per+q,base,-1);else stash_drop_va_old(per,base,-1);
            } else if(kind==1) {
                if (q) stash_drop_range_new(per+q,base,32,4);else stash_drop_range_old(per,base,32,4);
            } else {
                fill(cpu+q,n,0x100000000ull,stride,1,0);
                if(q)hv_tlb_switch_user_new(cpu+q,(1ull<<48)|1,0xabcd);else hv_tlb_switch_user_old(cpu,(1ull<<48)|1,0xabcd);
            }
        }
        samples[q][r]=(stamp()-start)/reps;
    }
    check();
    for(int q=0;q<2;q++)qsort(samples[q],11,sizeof(double),cmp);
    printf("n=%4d stride=%2d kind=%d old %.0f new %.0f ns delta %+.1f%%\n",n,stride,kind,samples[0][5],samples[1][5],100*(samples[1][5]/samples[0][5]-1));
}
int main(void) {
    for(unsigned k=0;k<16384;k++) for(unsigned layout=0;layout<=1;layout++) for(unsigned t=0;t<3;t++) {
        uint16_t code=layout?k+(t<<14):k*4+t;
        for(unsigned j=0;j<24;j++){
            uint32_t offset=j<14?1u<<j:j*53;
            uint32_t first=(uint32_t)(k - offset + 0xf0000000u);
            assert((((code>>(layout?0:2))-first)&16383u)==offset);
        }
    }
    compare(6000);
    for(int n=16;n<=1024;n*=4)for(int stride=1;stride<=23;stride+=22)
        for(int k=0;k<3;k++)perf(n,stride,k);
    return 0;
}
'''

Path('index.c').write_text(p)

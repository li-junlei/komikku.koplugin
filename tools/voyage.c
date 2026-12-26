// Freestanding ARMv7, no dependency on a particular Kindle libc.
#include <arm_neon.h>
typedef unsigned char u8;
typedef short i16;
typedef struct { int first; i16 weight[24]; } Filter;

// Thresholded four-neighbour unsharp mask. Keep the previous original
// row so the in-place pass never feeds sharpened values into the filter.
void km_finish(u8 *data, int pitch, int w, int h, int strength, int diffuse,
               u8 *prev, i16 *errors) {
    if (strength && w>=3 && h>=3) {
        for (int x=0;x<w;x++) prev[x]=data[x];
        for (int y=1;y<h-1;y++) {
            u8 *p=data+y*pitch;
            int left=p[0];
            int x=1;
            for (;x+8<w;x+=8) {
                uint8x8_t v=vld1_u8(p+x);
                uint8x8_t l=vset_lane_u8(left,vld1_u8(p+x-1),0);
                uint16x8_t sum=vaddl_u8(l,vld1_u8(p+x+1));
                sum=vaddw_u8(sum,vld1_u8(prev+x));
                sum=vaddw_u8(sum,vld1_u8(p+x+pitch));
                int16x8_t d=vreinterpretq_s16_u16(vsubq_u16(vshll_n_u8(v,2),sum));
                int16x8_t a=vmaxq_s16(vsubq_s16(vabsq_s16(d),vdupq_n_s16(12)),vdupq_n_s16(0));
                a=vminq_s16(vrshrq_n_s16(vmulq_n_s16(a,strength),4),vdupq_n_s16(strength*6));
                int16x8_t delta=vbslq_s16(vcltq_s16(d,vdupq_n_s16(0)),vnegq_s16(a),a);
                left=vget_lane_u8(v,7);
                vst1_u8(prev+x,v);
                vst1_u8(p+x,vqmovun_s16(vaddq_s16(vreinterpretq_s16_u16(vmovl_u8(v)),delta)));
            }
            for (;x<w-1;x++) {
                int v=p[x], d=4*v-left-p[x+1]-prev[x]-p[x+pitch];
                prev[x]=left=v;
                int a=d<0?-d:d;
                int delta=a<=12?0:((a-12)*strength+8)>>4;
                if (delta>strength*6) delta=strength*6;
                v+=d<0?-delta:delta;
                p[x]=v<0?0:v>255?255:v;
            }
        }
    }
    if (!diffuse) return;
    // Serpentine Floyd-Steinberg. Two guard cells absorb edge errors.
    for (int y=0;y<h;y++) {
        u8 *p=data+y*pitch;
        int dir=(y&1)?-1:1;
        i16 *cur=errors+(y&1)*(w+2)+1;
        i16 *next=errors+(!(y&1))*(w+2)+1;
        int carry=0;
        for (int x=dir>0?0:w-1;x>=0 && x<w;x+=dir) {
            int v=p[x]+((cur[x]+carry+8)>>4);
            v=v<0?0:v>255?255:v;
            int q=((v+8)/17)*17;
            int e=v-q;
            p[x]=q;
            cur[x]=0;
            carry=7*e;
            next[x-dir]+=3*e;
            next[x]+=5*e;
            next[x+dir]+=e;
        }
        next[-1]=next[w]=0;
    }
}

void km_resize(const u8 *src, int stride, u8 *dst, int pitch, int w, int h,
               const Filter *fx, const Filter *fy, int nx, int ny, u8 *ring, int width) {
    int next=0, slot=0, index[24];
    for (int y=0;y<h;y++) {
        for (;next<fy[y].first+ny;next++) {
            const u8 *row=src+next*stride;
            u8 *out=ring+slot*w;
            for (int x=0;x<w;x++) {
                const u8 *p=row+fx[x].first;
                const i16 *k=fx[x].weight;
                int v=0;
                if (fx[x].first+16<=width && nx<=16) {
                    int16x8_t a=vreinterpretq_s16_u16(vmovl_u8(vld1_u8(p)));
                    int16x8_t b=vld1q_s16(k);
                    int32x4_t sum=vmull_s16(vget_low_s16(a),vget_low_s16(b));
                    sum=vmlal_s16(sum,vget_high_s16(a),vget_high_s16(b));
                    if (nx>8) {
                        a=vreinterpretq_s16_u16(vmovl_u8(vld1_u8(p+8)));
                        b=vld1q_s16(k+8);
                        sum=vmlal_s16(sum,vget_low_s16(a),vget_low_s16(b));
                        sum=vmlal_s16(sum,vget_high_s16(a),vget_high_s16(b));
                    }
                    int32x2_t pair=vadd_s32(vget_low_s32(sum),vget_high_s32(sum));
                    v=vget_lane_s32(vpadd_s32(pair,pair),0);
                } else for (int j=0;j<nx;j++) v+=p[j]*k[j];
                // Pillow rounds and clamps the intermediate L-mode image.
                v=(v+2048)>>12;
                out[x]=v<0?0:v>255?255:v;
            }
            if (++slot==ny) slot=0;
        }
        for (int j=0;j<ny;j++) index[j]=(slot+j>=ny?slot+j-ny:slot+j)*w;
        int x=0;
        for (;x+8<=w;x+=8) {
            int32x4_t a=vdupq_n_s32(0), b=a;
            for (int j=0;j<ny;j++) {
                int16x8_t row=vreinterpretq_s16_u16(vmovl_u8(vld1_u8(ring+index[j]+x)));
                a=vmlal_n_s16(a,vget_low_s16(row),fy[y].weight[j]);
                b=vmlal_n_s16(b,vget_high_s16(row),fy[y].weight[j]);
            }
            vst1_u8(dst+x,vqmovun_s16(vcombine_s16(vrshrn_n_s32(a,12),vrshrn_n_s32(b,12))));
        }
        for (;x<w;x++) {
            int v=0;
            for (int j=0;j<ny;j++) v+=ring[index[j]+x]*fy[y].weight[j];
            v=(v+2048)>>12;
            dst[x]=v<0?0:v>255?255:v;
        }
        dst+=pitch;
    }
}

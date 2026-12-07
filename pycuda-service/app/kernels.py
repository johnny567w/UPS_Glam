"""Kernels CUDA propios (se compilan con nvcc a través de PyCUDA).

Layout: imagen RGB uint8 intercalada (H x W x 3). Un hilo procesa un píxel.
Coordenadas globales: x = blockIdx.x*blockDim.x + threadIdx.x (igual para y).
Borde: replicate (clamp de coordenadas). Salida saturada a [0, 255].
"""

KERNEL_SOURCE = r"""
__device__ __forceinline__ int clampi(int v, int lo, int hi) {
    return v < lo ? lo : (v > hi ? hi : v);
}
__device__ __forceinline__ unsigned char sat_u8(float v) {
    v = rintf(v);
    return (unsigned char)(v < 0.0f ? 0.0f : (v > 255.0f ? 255.0f : v));
}

// ---- 1) MEDIA: convolución con máscara cuadrada (2r+1)^2 de coeficientes 1/n ----
extern "C" __global__ void media(const unsigned char* in, unsigned char* out,
                                 int width, int height, int radius)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    float acc0 = 0.f, acc1 = 0.f, acc2 = 0.f;
    for (int dy = -radius; dy <= radius; ++dy) {
        int yy = clampi(y + dy, 0, height - 1);
        for (int dx = -radius; dx <= radius; ++dx) {
            int xx = clampi(x + dx, 0, width - 1);
            int idx = (yy * width + xx) * 3;
            acc0 += in[idx]; acc1 += in[idx + 1]; acc2 += in[idx + 2];
        }
    }
    float n = (float)((2 * radius + 1) * (2 * radius + 1));
    int o = (y * width + x) * 3;
    out[o]     = sat_u8(acc0 / n);
    out[o + 1] = sat_u8(acc1 / n);
    out[o + 2] = sat_u8(acc2 / n);
}

// ---- 2) NITIDEZ: convolución 3x3  [0 -a 0; -a 1+4a -a; 0 -a 0] ----
extern "C" __global__ void nitidez(const unsigned char* in, unsigned char* out,
                                   int width, int height, float amount)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    int xl = clampi(x - 1, 0, width - 1), xr = clampi(x + 1, 0, width - 1);
    int yu = clampi(y - 1, 0, height - 1), yd = clampi(y + 1, 0, height - 1);
    int c  = (y  * width + x ) * 3;
    int l  = (y  * width + xl) * 3;
    int r  = (y  * width + xr) * 3;
    int u  = (yu * width + x ) * 3;
    int d  = (yd * width + x ) * 3;
    for (int ch = 0; ch < 3; ++ch) {
        float v = (1.0f + 4.0f * amount) * in[c + ch]
                - amount * (in[l + ch] + in[r + ch] + in[u + ch] + in[d + ch]);
        out[c + ch] = sat_u8(v);
    }
}

// ---- 3) LAPLACIANO: luminancia + convolución 3x3 [-1 -1 -1; -1 8 -1; -1 -1 -1] ----
__device__ __forceinline__ float luma(const unsigned char* in, int width, int height, int x, int y) {
    x = clampi(x, 0, width - 1); y = clampi(y, 0, height - 1);
    int i = (y * width + x) * 3;
    return 0.299f * in[i] + 0.587f * in[i + 1] + 0.114f * in[i + 2];
}
extern "C" __global__ void laplaciano(const unsigned char* in, unsigned char* out,
                                      int width, int height, float gain)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;

    float sum = 0.0f;
    for (int dy = -1; dy <= 1; ++dy)
        for (int dx = -1; dx <= 1; ++dx) {
            float k = (dx == 0 && dy == 0) ? 8.0f : -1.0f;
            sum += k * luma(in, width, height, x + dx, y + dy);
        }
    unsigned char g = sat_u8(gain * fabsf(sum));
    int o = (y * width + x) * 3;
    out[o] = g; out[o + 1] = g; out[o + 2] = g;
}

// =====================================================================================
// Filtros de composición (perrito, batalla, don_bosco). La DETECCIÓN de caras se hace
// antes en CPU (OpenCV, solo localización); todo el trabajo sobre píxeles va aquí.
// =====================================================================================

// Muestreo bilineal de un canal de una imagen intercalada con 'ch' canales (borde: clamp).
__device__ __forceinline__ float bilinear(const unsigned char* img, int w, int h, int ch, int c, float fx, float fy) {
    fx = fminf(fmaxf(fx, 0.0f), (float)(w - 1));
    fy = fminf(fmaxf(fy, 0.0f), (float)(h - 1));
    int x0 = (int)fx, y0 = (int)fy;
    int x1 = min(x0 + 1, w - 1), y1 = min(y0 + 1, h - 1);
    float ax = fx - x0, ay = fy - y0;
    float p00 = img[(y0 * w + x0) * ch + c], p10 = img[(y0 * w + x1) * ch + c];
    float p01 = img[(y1 * w + x0) * ch + c], p11 = img[(y1 * w + x1) * ch + c];
    return (p00 * (1 - ax) + p10 * ax) * (1 - ay) + (p01 * (1 - ax) + p11 * ax) * ay;
}

// ---- BLIT RGBA: escala un sprite (RGBA) al rectángulo destino y lo mezcla por alfa ----
// Un hilo por píxel del rectángulo destino (dw x dh) con origen (x0, y0); recorte contra la imagen.
// out = out*(1-a) + sprite*a,  a = alfa/255 * opacity
extern "C" __global__ void blit_rgba(unsigned char* img, int width, int height,
                                     const unsigned char* spr, int sw, int sh,
                                     int x0, int y0, int dw, int dh, float opacity)
{
    int tx = blockIdx.x * blockDim.x + threadIdx.x;
    int ty = blockIdx.y * blockDim.y + threadIdx.y;
    if (tx >= dw || ty >= dh) return;
    int x = x0 + tx, y = y0 + ty;
    if (x < 0 || y < 0 || x >= width || y >= height) return;

    float fx = (tx + 0.5f) * sw / dw - 0.5f;
    float fy = (ty + 0.5f) * sh / dh - 0.5f;
    float a = bilinear(spr, sw, sh, 4, 3, fx, fy) / 255.0f * opacity;
    if (a <= 0.0f) return;
    int o = (y * width + x) * 3;
    for (int c = 0; c < 3; ++c) {
        float s = bilinear(spr, sw, sh, 4, c, fx, fy);
        img[o + c] = sat_u8(img[o + c] * (1.0f - a) + s * a);
    }
}

// ---- GRADE GAME: look de videojuego (transformación de color + viñeta) ----
// sat = 1 + 0.8k (sobre la luminancia), contraste 1 + 0.35k alrededor de 128,
// tinte cálido (+12k R, -10k B) y viñeta radial 1 - 0.45k * r^2.
extern "C" __global__ void grade_game(const unsigned char* in, unsigned char* out,
                                      int width, int height, float k)
{
    int x = blockIdx.x * blockDim.x + threadIdx.x;
    int y = blockIdx.y * blockDim.y + threadIdx.y;
    if (x >= width || y >= height) return;
    int i = (y * width + x) * 3;
    float r = in[i], g = in[i + 1], b = in[i + 2];
    float l = 0.299f * r + 0.587f * g + 0.114f * b;
    float sat = 1.0f + 0.8f * k, con = 1.0f + 0.35f * k;
    float nx = (x - 0.5f * width) / (0.5f * width), ny = (y - 0.5f * height) / (0.5f * height);
    float vig = 1.0f - 0.45f * k * 0.5f * (nx * nx + ny * ny);
    float c[3] = {r, g, b};
    float tint[3] = {12.0f * k, 0.0f, -10.0f * k};
    for (int ch = 0; ch < 3; ++ch) {
        float v = l + (c[ch] - l) * sat;          // saturación
        v = (v - 128.0f) * con + 128.0f;           // contraste
        out[i + ch] = sat_u8((v + tint[ch]) * vig);
    }
}

// ---- REGION SUM: suma por canal de un rectángulo (reducción en memoria compartida) ----
// Cada bloque 16x16 reduce sus 256 píxeles en shared memory y suma con atomicAdd.
extern "C" __global__ void region_sum(const unsigned char* img, int width, int height,
                                      int rx, int ry, int rw, int rh, float* sums)
{
    __shared__ float s[3][256];
    int tx = blockIdx.x * blockDim.x + threadIdx.x;
    int ty = blockIdx.y * blockDim.y + threadIdx.y;
    int t = threadIdx.y * blockDim.x + threadIdx.x;
    int x = rx + tx, y = ry + ty;
    bool in = tx < rw && ty < rh && x >= 0 && y >= 0 && x < width && y < height;
    for (int c = 0; c < 3; ++c) s[c][t] = in ? (float)img[(y * width + x) * 3 + c] : 0.0f;
    __syncthreads();
    for (int stride = 128; stride > 0; stride >>= 1) {
        if (t < stride) for (int c = 0; c < 3; ++c) s[c][t] += s[c][t + stride];
        __syncthreads();
    }
    if (t == 0) for (int c = 0; c < 3; ++c) atomicAdd(&sums[c], s[c][0]);
}

// ---- FACE PASTE: pega la cara (rect. fuente) dentro de una elipse de la plantilla ----
// Un hilo por píxel del rectángulo que envuelve la elipse (centro cx,cy; radios rx,ry).
// d = sqrt(u^2+v^2) con u=(x-cx)/rx, v=(y-cy)/ry; alfa = 1 si d < 1-feather, rampa lineal
// hasta 0 en el borde. Color: ganancia por canal (igualar tono de la escena) y mezcla a sepia
// 'tone'. Resultado: dst = dst*(1-a) + cara*a.
extern "C" __global__ void face_paste(unsigned char* dst, int dw, int dh,
                                      const unsigned char* src, int sw, int sh,
                                      float sx0, float sy0, float sW, float sH,
                                      float cx, float cy, float rx, float ry,
                                      float gr, float gg, float gb, float tone, float feather)
{
    int tx = blockIdx.x * blockDim.x + threadIdx.x;
    int ty = blockIdx.y * blockDim.y + threadIdx.y;
    int bx0 = (int)floorf(cx - rx), by0 = (int)floorf(cy - ry);
    int x = bx0 + tx, y = by0 + ty;
    if (tx > (int)(2.0f * rx) + 1 || ty > (int)(2.0f * ry) + 1) return;
    if (x < 0 || y < 0 || x >= dw || y >= dh) return;

    float u = (x - cx) / rx, v = (y - cy) / ry;
    float d = sqrtf(u * u + v * v);
    if (d >= 1.0f) return;
    float a = d < 1.0f - feather ? 1.0f : (1.0f - d) / feather;

    float fx = sx0 + (u * 0.5f + 0.5f) * sW;
    float fy = sy0 + (v * 0.5f + 0.5f) * sH;
    float c[3] = {bilinear(src, sw, sh, 3, 0, fx, fy) * gr,
                  bilinear(src, sw, sh, 3, 1, fx, fy) * gg,
                  bilinear(src, sw, sh, 3, 2, fx, fy) * gb};
    float l = 0.299f * c[0] + 0.587f * c[1] + 0.114f * c[2];
    float sep[3] = {l * 1.07f, l * 0.94f, l * 0.76f};
    int o = (y * dw + x) * 3;
    for (int ch = 0; ch < 3; ++ch) {
        float v2 = c[ch] * (1.0f - tone) + sep[ch] * tone;
        dst[o + ch] = sat_u8(dst[o + ch] * (1.0f - a) + v2 * a);
    }
}
"""

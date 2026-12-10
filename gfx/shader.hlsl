cbuffer Constants : register(b0) {
	float4x4 u_view_proj;
	float4x4 u_shadow_vp;
	float4   u_color;
	float4   u_eye_pos;
	float    u_shadow_texel;
	uint     u_unlit;
};

Texture2D              u_tex         : register(t0);
Texture2D<float>       u_shadow_map  : register(t1);
SamplerState           u_sampler     : register(s0);
SamplerComparisonState u_shadow_samp : register(s1);

struct VS_In {
	float3 pos    : POSITION;
	float3 normal : NORMAL;
	float2 uv     : TEXCOORD;
};

struct VS_Out {
	float4 clip_pos  : SV_POSITION;
	float3 world_pos : TEXCOORD0;
	float3 normal    : TEXCOORD1;
	float2 uv        : TEXCOORD2;
};

VS_Out vs_main(VS_In inp) {
	VS_Out o;
	o.clip_pos  = mul(u_view_proj, float4(inp.pos, 1.0));
	o.world_pos = inp.pos;
	o.normal    = inp.normal;
	o.uv        = inp.uv;
	return o;
}

float3 aces(float3 x) {
	return saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
}

float shadow(float3 pos, float3 N) {
	float3 p = mul(u_shadow_vp, float4(pos + N * 2.0, 1.0)).xyz;
	float fade = saturate((1.0 - max(abs(p.x), abs(p.y))) * 8.0);
	if (fade <= 0.0 || p.z <= 0.0 || p.z >= 1.0) return 1.0;

	float2 uv = p.xy * float2(0.5, -0.5) + 0.5;
	float s = 0.0;
	[unroll] for (int y = -1; y <= 1; y++)
	[unroll] for (int x = -1; x <= 1; x++)
		s += u_shadow_map.SampleCmpLevelZero(u_shadow_samp, uv + float2(x, y) * (u_shadow_texel * 1.4), p.z - 0.0001);
	return lerp(1.0, s / 9.0, fade);
}

float4 ps_main(VS_Out inp) : SV_TARGET {
	float4 tex = u_tex.Sample(u_sampler, inp.uv) * u_color;
	if (u_unlit != 0u) return float4(pow(max(tex.rgb, 0.0), 1.0 / 2.2), tex.a);

	float3 N = normalize(inp.normal);
	float3 L = normalize(float3(0.5, 1.0, 0.35));
	float3 V = u_eye_pos.xyz - inp.world_pos;
	float  d = length(V);
	V /= max(d, 1e-4);

	float ndotl = saturate(dot(N, L));
	float vis   = ndotl > 0.0 ? shadow(inp.world_pos, N) : 0.0;
	float hemi  = N.y * 0.5 + 0.5;

	float3 light = lerp(float3(0.14, 0.12, 0.11), float3(0.24, 0.34, 0.52), hemi);
	light += float3(0.12, 0.16, 0.24) * saturate(dot(N, normalize(float3(-0.5, 0.4, -0.35))));
	light += float3(1.35, 1.22, 1.02) * (ndotl * vis);

	float3 H    = (L + V) / max(length(L + V), 1e-4);
	float  spec = pow(saturate(dot(N, H)), 48.0) * (ndotl * vis) * 0.18;
	float  rim  = pow(1.0 - saturate(dot(N, V)), 5.0) * hemi * 0.12;
	float3 col  = tex.rgb * light + float3(1.0, 0.95, 0.85) * spec + float3(0.3, 0.45, 0.7) * rim;

	float fog = 1.0 - exp(-max(d - 4000.0, 0.0) * 0.000018);
	col = lerp(col, float3(0.26, 0.40, 0.66), fog * 0.45);
	return float4(pow(aces(col), 1.0 / 2.2), tex.a);
}

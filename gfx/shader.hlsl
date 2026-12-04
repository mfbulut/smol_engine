cbuffer Constants : register(b0) {
	float4x4 u_view_proj;
	float4x4 u_shadow_vp;
	float4   u_color;
	float    u_shadow_texel;
	uint     u_unlit;
};

Texture2D u_tex                      : register(t0);
Texture2D<float> u_shadow_map        : register(t1);
SamplerState u_sampler               : register(s0);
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

float sample_shadow(float3 world_pos, float3 N, float3 L) {
	float ndotl = saturate(dot(N, L));
	float3 biased = world_pos + N * (1.5 + 2.5 * (1.0 - ndotl));

	float4 sc = mul(u_shadow_vp, float4(biased, 1.0));
	float3 proj = sc.xyz / sc.w;
	float edge = max(abs(proj.x), abs(proj.y));
	if (edge >= 1.0 || proj.z <= 0.0 || proj.z >= 1.0) return 1.0;

	float2 uv = float2(proj.x * 0.5 + 0.5, -proj.y * 0.5 + 0.5);
	float depth = proj.z - 0.0001;

	float sum = 0.0;
	[unroll]
	for (int y = -1; y <= 1; ++y) {
		[unroll]
		for (int x = -1; x <= 1; ++x) {
			sum += u_shadow_map.SampleCmpLevelZero(u_shadow_samp, uv + float2(x, y) * u_shadow_texel, depth);
		}
	}
	float fade = saturate((1.0 - edge) / 0.12);
	return lerp(1.0, sum / 9.0, fade);
}

float4 ps_main(VS_Out inp) : SV_TARGET {
	float4 tex = u_tex.Sample(u_sampler, inp.uv);
	float3 base  = tex.rgb * u_color.rgb;
	float  alpha = tex.a * u_color.a;
	if (u_unlit != 0u) {
		return float4(pow(max(base, 0.0), 1.0 / 2.2), alpha);
	}

	float3 N = normalize(inp.normal);
	float3 L0 = normalize(float3(0.5, 1.0, 0.35));
	float3 L1 = normalize(float3(-0.4, 0.6, -0.5));
	float ndotl0 = max(dot(N, L0), 0.0);
	float vis = ndotl0 > 0.0 ? sample_shadow(inp.world_pos, N, L0) : 1.0;

	float3 light = lerp(float3(0.07, 0.06, 0.05), float3(0.22, 0.26, 0.34), N.y * 0.5 + 0.5);
	light += float3(0.85, 0.82, 0.76) * (ndotl0 * vis);
	light += float3(0.22, 0.28, 0.36) * max(dot(N, L1), 0.0);

	float3 color = saturate(base * light);
	return float4(pow(color, 1.0 / 2.2), alpha);
}

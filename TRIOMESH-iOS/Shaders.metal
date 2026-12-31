#include <metal_stdlib>
using namespace metal;

// Interleaved engine vertex: position + normal, 6 packed floats (24 bytes),
// matching triomesh_vertex from the C ABI.
struct EngineVertexIn {
    packed_float3 position;
    packed_float3 normal;
};

struct ViewportUniforms {
    float4x4 modelMatrix;
    float4x4 viewProjectionMatrix;
    float4 cameraPosition;
    float4 baseColor;
    float4 selection;   // z: flat grid color, w: unlit edge
    float4 light;       // x ambient, y key intensity
    float4 surface;     // x roughness, y metallic
};

struct VertexOut {
    float4 position [[position]];
    float3 worldPosition;
    float3 worldNormal;
};

vertex VertexOut triomesh_vertex_main(const device EngineVertexIn *vertices [[buffer(0)]],
                                      constant ViewportUniforms &uniforms [[buffer(2)]],
                                      uint vertexID [[vertex_id]]) {
    VertexOut out;
    const EngineVertexIn in = vertices[vertexID];
    const float4 worldPosition = uniforms.modelMatrix * float4(in.position, 1.0);
    out.position = uniforms.viewProjectionMatrix * worldPosition;
    out.worldPosition = worldPosition.xyz;

    // Model matrices are composed as translate * rotate * scale, so the normal
    // transform is the linear part rescaled by 1/s^2 (avoids an inverse).
    const float3x3 linear = float3x3(uniforms.modelMatrix[0].xyz,
                                     uniforms.modelMatrix[1].xyz,
                                     uniforms.modelMatrix[2].xyz);
    const float3 axisScale = float3(length(linear[0]), length(linear[1]), length(linear[2]));
    out.worldNormal = linear * (float3(in.normal) / (axisScale * axisScale));
    return out;
}

fragment float4 triomesh_fragment_main(VertexOut in [[stage_in]],
                                       constant ViewportUniforms &uniforms [[buffer(2)]]) {
    const float3 viewDirection = normalize(uniforms.cameraPosition.xyz - in.worldPosition);
    float3 normal = normalize(in.worldNormal);
    // Two-sided lighting: the viewport renders with back-face culling disabled.
    if (dot(normal, viewDirection) < 0.0) {
        normal = -normal;
    }

    if (uniforms.selection.z > 0.5) {
        return float4(uniforms.baseColor.rgb, uniforms.baseColor.a);
    }

    if (uniforms.selection.w > 0.5) {
        return float4(uniforms.baseColor.rgb, 1.0);
    }

    const float keyScale = max(uniforms.light.y, 0.0);
    const float roughness = clamp(uniforms.surface.x, 0.04, 1.0);
    const float metallic = clamp(uniforms.surface.y, 0.0, 1.0);
    const float3 keyDirection = normalize(float3(0.45, 0.8, 0.6));
    const float diffuse = max(dot(normal, keyDirection), 0.0) * keyScale;
    const float3 halfway = normalize(keyDirection + viewDirection);
    const float shininess = mix(96.0, 6.0, roughness);
    const float specular = pow(max(dot(normal, halfway), 0.0), shininess) * (1.0 - roughness) * keyScale;
    const float fill = max(dot(normal, normalize(float3(-0.55, 0.3, -0.65))), 0.0) * 0.18 * keyScale;
    const float ambient = clamp(uniforms.light.x, 0.0, 1.0);
    const float3 specularColor = mix(float3(1.0), uniforms.baseColor.rgb, metallic);

    const float3 color = uniforms.baseColor.rgb * (ambient + diffuse * mix(1.0, 0.2, metallic) + fill) + specularColor * specular;
    return float4(color, 1.0);
}

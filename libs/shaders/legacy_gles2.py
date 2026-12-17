"""Build-time GLSL ES 1.00 sources for the dedicated legacy Android renderer."""
import re

def convert_shader(name: str, text: str) -> str:
    vertex = name.endswith('VSH')
    text = text.replace('#define TILE_BACKGROUND_MAX_COUNT 64', '#define TILE_BACKGROUND_MAX_COUNT 16')
    if name == 'TILE_BACKGROUND_VSH':
        text = re.sub(r'vec2 quadVertex = vec2\(gl_VertexID & 1, \(gl_VertexID >> 1\) & 1\);',
                      'vec2 quadVertex = a_legacyQuadVertex;', text)
        text = text.replace('gl_InstanceID', 'u_legacyInstanceId')
        text = 'attribute vec2 a_legacyQuadVertex;\nuniform int u_legacyInstanceId;\n' + text
    # Legacy texture pools use individual 2-D textures instead of array textures.
    if name == 'TILE_BACKGROUND_ARRAY_FSH':
        text = text.replace('sampler2DArray', 'sampler2D')
        text = re.sub(r'texture\(u_colorTex,\s*v_texCoords\)', 'texture(u_colorTex, v_texCoords.xy)', text)
    text = re.sub(r'\bin\b', 'attribute' if vertex else 'varying', text)
    if vertex:
        text = re.sub(r'\bout\b', 'varying', text)
    else:
        text = re.sub(r'\bout\s+(?:(?:LOW_P|MEDIUM_P|HIGH_P)\s+)?vec4\s+v_FragColor\s*;', '', text)
        text = re.sub(r'\bv_FragColor\b', 'gl_FragColor', text)
    text = re.sub(r'\btexture\s*\(', 'texture2D(', text)
    # SMAA textures have no mipmap chain; bias zero samples the same base level.
    text = re.sub(r'\btextureLod\s*\(', 'texture2D(', text)
    if name == 'SMAA_BLENDING_WEIGHT_FSH':
        text = text.replace('textureLodOffset(tex, coord, 0.0, offset)',
                            'texture2D(tex, (coord) + vec2(offset) * u_framebufferMetrics.xy)')
        text = text.replace('round((v))', 'floor((v) + 0.5)')
    if not vertex:
        text = '#extension GL_OES_standard_derivatives : enable\n' + text
    # Fragment high precision is optional on ES2. Keep cross-stage varyings
    # compatible while retaining full precision for vertex geometry and matrices.
    text = re.sub(r'\bvarying\s+(vec[234]|mat[234]|float)\b', r'varying MEDIUM_P \1', text)
    text = re.sub(r'\buniform\s+(vec4)\s+(u_routeParams|u_framebufferMetrics)\b', r'uniform MEDIUM_P \1 \2', text)
    if vertex:
        text = text.replace('precision MAXPREC float;', 'precision highp float;')
    return text

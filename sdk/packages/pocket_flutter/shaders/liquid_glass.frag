#version 460 core
#include <flutter/runtime_effect.glsl>

// Optical math reused from the original pocketjs_flutter_demo shader,
// with opt-in material optics adapted from AndrewPrifer/liquid-dom
// (commit dd342ab663d718e8b4edf4cd39983b9a873360a7, MIT License,
// Copyright (c) 2026 Andras Prifer) and 0kzh/glisse v0.6.0
// (corner-turned bevel normals, 7-tap continuous spectral dispersion,
// iOS 26.1 bowed corner-widened rim + inner lip glow, and pointer-tracked
// press illumination; MIT License, Copyright (c) Kelvin Zhang).
// The old fixed player/tab/search bodies are removed: one retained surface
// describes one JS component. No application layout belongs in this shader.
uniform vec2 uSize;          // 0, 1: engine-provided backdrop texture pixels
uniform vec2 uLensPos;       // 2, 3: lens center normalized to the retained canvas
uniform vec2 uSurfaceSize;   // 4, 5: retained canvas logical size
uniform vec4 uShapeParams;   // 6..9: normalized width, height, radius, shapeType (0=rounded, 1=pill, 2=circle)
uniform vec4 uGlassOptics;   // 10..13: edgeIntensity, rimIntensity, baseIntensity, tintOpacity
uniform vec4 uExtraOptics;   // 14..17: cornerBoost, rippleEffect, warpFlag, isPressedFlag

uniform float uBlur;         // 18: JS frosted radius in logical pixels
uniform vec4 uMaterial;      // 19..22: optional JS neutral veil strength and RGB
uniform float uMaterialVariant; // 23: 0 legacy, 1 regular, 2 clear
// Local jelly pull, in logical surface coordinates relative to the lens
// centre.  The anchor and radius keep the deformation confined to the part
// of a control touched by the drag; zero values preserve the old rendering.
uniform vec4 uDeformation;      // 24..27: anchorX, anchorY, offsetX, offsetY
uniform float uDeformationRadius; // 28: local influence radius
uniform float uMagnification; // 29: optional local lens scale, 1.0 = disabled
// JS-owned crossfade alpha for the whole optical contribution (shadow, frost,
// refraction and rim). A CompositorSurface is not affected by ancestor View
// opacity, so overlays fade the glass through this uniform instead.
uniform float uOpacity;         // 30: 0 = untouched backdrop, 1 = full glass
// Extended liquid-dom optical uniforms (indices 31..42). Zero-initialized
// defaults preserve calibrated material values cleanly.
uniform vec4 uLiquidOptics;     // 31..34: cornerSmoothing, surfaceProfile (0=convex,1=concave,2=lip), ior (<=0.05 => 1.5), dispersion (<0 auto)
uniform vec4 uLiquidLight;      // 35..38: lightDirX, lightDirY, specularOpacity (<0 auto), companionSmoothing
uniform vec4 uCompanionRect;    // 39..42: companionOffsetX, companionOffsetY, companionHalfW, companionHalfH

uniform sampler2D uTexture;  // Sampler 0: Pre-rasterized L1-cached background scene texture

out vec4 fragColor;

float sdRoundedBox(vec2 p, vec2 b, float r) {
  vec2 q = abs(p) - b + r;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
}

float superellipseLength(vec2 v, float exponent) {
  vec2 a = max(abs(v), vec2(0.0));
  float m = max(a.x, a.y);
  if (m <= 1e-5) return 0.0;
  vec2 n = a / m;
  float px = n.x > 1e-6 ? pow(n.x, exponent) : 0.0;
  float py = n.y > 1e-6 ? pow(n.y, exponent) : 0.0;
  return m * pow(px + py, 1.0 / exponent);
}

float sdSmoothRoundRect(vec2 p, vec2 b, float r, float cornerSmoothing) {
  float cornerLimit = min(b.x, b.y);
  float clampedRadius = clamp(r, 0.0, cornerLimit);
  vec2 q = abs(p) - b + vec2(clampedRadius);
  float maxSmoothingThatFits = clampedRadius > 1e-4
      ? max(cornerLimit / clampedRadius - 1.0, 0.0)
      : 0.0;
  float effectiveSmoothing = min(clamp(cornerSmoothing, 0.0, 1.0), maxSmoothingThatFits);
  float exponent = 2.0 + effectiveSmoothing * (10.0 / 3.0);
  float cornerDistance = superellipseLength(max(q, vec2(0.0)), exponent);
  return cornerDistance + min(max(q.x, q.y), 0.0) - clampedRadius;
}

float sdCircle(vec2 p, float r) {
  return length(p) - r;
}

float sampleChannelR(vec2 uv) {
  return texture(uTexture, clamp(uv, 0.002, 0.998)).r;
}

float sampleChannelB(vec2 uv) {
  return texture(uTexture, clamp(uv, 0.002, 0.998)).b;
}

// 7-tap continuous spectral dispersion along the refracted bevel axis
// (adapted from 0kzh/glisse src/internal/optics.ts, MIT License).
// Integrates red/green/blue smoothly across the dispersion span so sharp
// backdrop edges form a continuous prism rather than 3 discrete RGB bands.
vec3 sampleSpectrum7(vec2 uvCenter, vec2 deltaR, vec2 deltaB) {
  vec3 a = texture(uTexture, clamp(uvCenter + deltaR, 0.002, 0.998)).rgb;
  vec3 b = texture(uTexture, clamp(uvCenter + deltaR * 0.6667, 0.002, 0.998)).rgb;
  vec3 c = texture(uTexture, clamp(uvCenter + deltaR * 0.3333, 0.002, 0.998)).rgb;
  vec3 d = texture(uTexture, clamp(uvCenter, 0.002, 0.998)).rgb;
  vec3 e = texture(uTexture, clamp(uvCenter + deltaB * 0.3333, 0.002, 0.998)).rgb;
  vec3 f = texture(uTexture, clamp(uvCenter + deltaB * 0.6667, 0.002, 0.998)).rgb;
  vec3 g = texture(uTexture, clamp(uvCenter + deltaB, 0.002, 0.998)).rgb;
  return vec3(
    (a.r + b.r * 0.6667 + c.r * 0.3333) * 0.5,
    (b.g * 0.3333 + c.g * 0.6667 + d.g + e.g * 0.6667 + f.g * 0.3333) * 0.3333333,
    (e.b * 0.3333 + f.b * 0.6667 + g.b) * 0.5
  );
}

vec2 deformPosition(vec2 fragPos, vec2 lensCenter) {
  vec2 offset = uDeformation.zw;
  float radius = uDeformationRadius;
  if (radius <= 0.001 || dot(offset, offset) <= 0.000001) return fragPos;
  vec2 local = fragPos - lensCenter;
  float distanceToAnchor = length(local - uDeformation.xy);
  // A compact smooth kernel gives a soft jelly shoulder.  The falloff is
  // exactly zero at the radius, so untouched parts of the same control keep
  // their original silhouette and pixel values.
  float influence = 1.0 - smoothstep(0.0, radius, distanceToAnchor);
  return fragPos - offset * influence;
}

// Generic single-component SDF + normal-gated conservative smooth union for
// optional companion fusion (adapted from AndrewPrifer/liquid-dom).
float primarySDF(vec2 relScaled, vec2 halfSize, float radius, float shapeType) {
  if (shapeType > 1.5) return sdCircle(relScaled, min(halfSize.x, halfSize.y));
  float effectiveRadius = shapeType > 0.5 ? min(halfSize.x, halfSize.y) : radius;
  float clampedRadius = min(effectiveRadius, min(halfSize.x, halfSize.y));
  if (uMaterialVariant > 0.5 && shapeType < 0.5) {
    float smoothing = uLiquidOptics.z > 0.05 ? clamp(uLiquidOptics.x, 0.0, 1.0) : 0.6;
    return sdSmoothRoundRect(relScaled, halfSize, clampedRadius, smoothing);
  }
  return sdRoundedBox(relScaled, halfSize, clampedRadius);
}

float sceneSDF(vec2 fragPos, vec2 lensCenter, vec2 halfSize, float radius, float shapeType) {
  vec2 rel = fragPos - lensCenter;
  float pressScale = (uExtraOptics.w > 0.5) ? 1.03 : 1.0;
  vec2 relScaled = rel * pressScale;
  float d1 = primarySDF(relScaled, halfSize, radius, shapeType);
  if (uMaterialVariant > 0.5 && uCompanionRect.z > 0.5 && uCompanionRect.w > 0.5 && uLiquidLight.w > 0.5) {
    vec2 cHalf = uCompanionRect.zw;
    float cRad = min(cHalf.x, cHalf.y);
    vec2 cRel = relScaled - uCompanionRect.xy;
    float d2 = sdRoundedBox(cRel, cHalf, cRad);
    float k = uLiquidLight.w;
    if (abs(d1 - d2) >= k) return min(d1, d2);
    float g1x = primarySDF(relScaled + vec2(1.0, 0.0), halfSize, radius, shapeType)
              - primarySDF(relScaled - vec2(1.0, 0.0), halfSize, radius, shapeType);
    float g1y = primarySDF(relScaled + vec2(0.0, 1.0), halfSize, radius, shapeType)
              - primarySDF(relScaled - vec2(0.0, 1.0), halfSize, radius, shapeType);
    vec2 rawG1 = vec2(g1x, g1y);
    float len1 = length(rawG1);
    vec2 g1 = len1 < 1e-4 ? vec2(0.0, -1.0) : rawG1 / len1;

    float g2x = sdRoundedBox(cRel + vec2(1.0, 0.0), cHalf, cRad)
              - sdRoundedBox(cRel - vec2(1.0, 0.0), cHalf, cRad);
    float g2y = sdRoundedBox(cRel + vec2(0.0, 1.0), cHalf, cRad)
              - sdRoundedBox(cRel - vec2(0.0, 1.0), cHalf, cRad);
    vec2 rawG2 = vec2(g2x, g2y);
    float len2 = length(rawG2);
    vec2 g2 = len2 < 1e-4 ? vec2(0.0, -1.0) : rawG2 / len2;

    float alignment = clamp(dot(g1, g2), -1.0, 1.0);
    float normAngle = acos(alignment) * 0.318309886;
    float gate = clamp(normAngle + normAngle * normAngle - normAngle * normAngle * normAngle, 0.0, 1.0);
    float blendK = k * gate;
    if (blendK <= 0.0001) return min(d1, d2);
    float progress = clamp(1.0 - abs(d1 - d2) / blendK, 0.0, 1.0);
    if (progress <= 0.0001) return min(d1, d2);
    float invP = 1.0 - progress;
    float remapped = clamp(progress - 0.35 * progress * invP * invP, 0.0, 1.0);
    float correction = blendK * 0.25 * remapped * remapped;
    return min(d1, d2) - correction;
  }
  return d1;
}

vec2 evaluateHeightProfile(float profileIndex, float x) {
  float cx = clamp(x, 0.0, 1.0);
  float u = 1.0 - cx;
  float u2 = u * u;
  float u3 = u2 * u;
  float u4 = u2 * u2;
  float ch = sqrt(max(1.0 - u4, 0.0001));
  float cd = 2.0 * u3 / ch;
  if (profileIndex < 0.5) {
    return vec2(ch, cd);
  }
  float nh = 1.0 - ch;
  float nd = -cd;
  if (profileIndex < 1.5) {
    return vec2(nh, nd);
  }
  float blend = cx * cx * cx * (cx * (cx * 6.0 - 15.0) + 10.0);
  float blendDeriv = 30.0 * cx * cx * (cx * (cx - 2.0) + 1.0);
  return vec2(mix(ch, nh, blend), mix(cd, nd, blend) + (nh - ch) * blendDeriv);
}

float deformedSceneSDF(vec2 fragPos, vec2 lensCenter, vec2 halfSize, float radius, float shapeType) {
  return sceneSDF(deformPosition(fragPos, lensCenter), lensCenter, halfSize, radius, shapeType);
}

void main() {
  vec2 fragPos = FlutterFragCoord().xy;
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
  fragPos.y = uSize.y - fragPos.y;
#endif
  vec2 uv = clamp(fragPos / max(uSize, vec2(1.0)), 0.001, 0.999);

  // Geometry is canvas-relative, not relative to the filter's clip. Work in
  // logical units so a high-density screen keeps the same optical thickness.
  fragPos = uv * uSurfaceSize;
  vec2 lensCenter = uLensPos * uSurfaceSize;
  vec2 halfSize = uShapeParams.xy * uSurfaceSize * 0.5;
  float radius = uShapeParams.z * uSurfaceSize.x;
  float shapeType = uShapeParams.w;

  vec2 originalFragPos = fragPos;
  vec2 deformedFragPos = deformPosition(fragPos, lensCenter);
  vec2 deformationShift = deformedFragPos - originalFragPos;
  float d = deformedSceneSDF(fragPos, lensCenter, halfSize, radius, shapeType);
  vec3 rawBg = texture(uTexture, uv).rgb;
  float materialVariant = clamp(uMaterialVariant, 0.0, 2.0);
  bool optInMaterial = materialVariant > 0.5;
  float surfaceOpacity = clamp(uOpacity, 0.0, 1.0);

  // Fast-path 1: Pixels outside the 16px shadow band skip all extra SDF & exp() calls!
  if (d > 16.0 || surfaceOpacity <= 0.002) {
    fragColor = vec4(rawBg, 1.0);
  } else if (d > 0.6) {
    // Fast-path 2: Narrow shadow band around glass silhouette (0.6 < d <= 16.0)
    float dShadow = deformedSceneSDF(fragPos - vec2(0.0, 4.5), lensCenter, halfSize, radius, shapeType);
    float shadow = 0.0;
    if (optInMaterial) {
      float outerFade = 1.0 - smoothstep(10.8, 15.8, d);
      float sdNorm = max(0.0, dShadow) / 6.2;
      float sdSqrt = sqrt(sdNorm);
      float sdPow = mix(sdNorm * sdSqrt, sdNorm * sdNorm, 0.30);
      float bell = sdNorm > 1e-5 ? exp(-sdPow) : 1.0;
      float shadowStrength = materialVariant > 1.5 ? 0.075 : 0.11;
      shadow = bell * shadowStrength * smoothstep(0.0, 1.4, d) * outerFade * surfaceOpacity;
    } else {
      shadow = exp(-max(0.0, dShadow) / 8.0) * 0.30 * smoothstep(0.0, 1.4, d) * surfaceOpacity;
    }
    fragColor = vec4(rawBg * (1.0 - shadow), 1.0);
  } else {

  float edgeIntensity = uGlassOptics.x;
  float rimIntensity  = uGlassOptics.y;
  float baseIntensity = uGlassOptics.z;
  float tintOpacity   = uGlassOptics.w;

  float cornerBoost   = uExtraOptics.x;
  float rippleEffect  = uExtraOptics.y;
  float warpFlag      = uExtraOptics.z;
  float isPressed     = uExtraOptics.w;

  // 2. SDF Gradient: symmetric central differences for opt-in materials,
  //    retained 2-sample forward differences for legacy variant 0.
  vec2 grad2D;
  if (optInMaterial) {
    float dx = deformedSceneSDF(fragPos + vec2(1.0, 0.0), lensCenter, halfSize, radius, shapeType)
             - deformedSceneSDF(fragPos - vec2(1.0, 0.0), lensCenter, halfSize, radius, shapeType);
    float dy = deformedSceneSDF(fragPos + vec2(0.0, 1.0), lensCenter, halfSize, radius, shapeType)
             - deformedSceneSDF(fragPos - vec2(0.0, 1.0), lensCenter, halfSize, radius, shapeType);
    vec2 rawGrad = vec2(dx, dy);
    float gradLen = length(rawGrad);
    grad2D = gradLen < 1e-4 ? vec2(0.0, -1.0) : rawGrad / gradLen;
  } else {
    float dx = deformedSceneSDF(fragPos + vec2(1.0, 0.0), lensCenter, halfSize, radius, shapeType) - d;
    float dy = deformedSceneSDF(fragPos + vec2(0.0, 1.0), lensCenter, halfSize, radius, shapeType) - d;
    grad2D = normalize(vec2(dx, dy) + vec2(1e-5));
  }

  // 3. The retained legacy recipe uses a fixed 14px bevel. Opt-in Apple
  // materials use liquid-dom's convex squircle bevel height profile so the
  // perimeter refracts crisply while the flat interior stays distortion-free.
  float distFromEdge = max(0.0, -d);
  float minHalf = max(1.0, min(halfSize.x, halfSize.y));
  float thickBoost = optInMaterial ? clamp((uMaterial.x - 0.30) * 1.4, 0.0, 0.35) : 0.0;
  float bezelWidth = optInMaterial
      ? (materialVariant > 1.5
          ? clamp(minHalf * 0.28, 6.0, 16.0)
          : clamp(minHalf * (0.34 + thickBoost * 0.10), 8.0, 24.0))
      : 14.0;
  float r = clamp(1.0 - distFromEdge / bezelWidth, 0.0, 1.0);
  float rCurve = r * r * (3.0 - 2.0 * r);
  float pressBoost = (isPressed > 0.5) ? 1.18 : 1.0;

  float bezelProgress = clamp((distFromEdge + 0.35) / max(bezelWidth, 1.0), 0.0, 1.0);
  float activeProfile = uLiquidOptics.z > 0.05 ? uLiquidOptics.y : 0.0;
  vec2 prof = evaluateHeightProfile(activeProfile, bezelProgress);
  float profileHeight = prof.x;
  float flatHeight = evaluateHeightProfile(activeProfile, 1.0).x;
  float surfaceDerivative = distFromEdge > bezelWidth ? 0.0 : prof.y;
  float clampedSlope = clamp(surfaceDerivative, -3.6, 3.6);

  float zHeight = sqrt(max(0.04, 1.0 - rCurve * rCurve * 0.90));
  float xySlope = (rCurve / max(0.22, zHeight)) * 1.48;

  // Turn the bevel normal smoothly around corners narrower than `bezelWidth`
  // (`turn = min(max(radius, bezelWidth), minHalf)`, 0kzh/glisse optics.ts)
  // to eliminate 45-degree diagonal miter creases on small-radius cards/inputs.
  vec2 bevelGrad2D = grad2D;
  bool hasCompanionBridge = uCompanionRect.z > 0.5 && uCompanionRect.w > 0.5 && uLiquidLight.w > 0.5;
  if (optInMaterial && !hasCompanionBridge && shapeType < 0.5) {
    float clampedCorner = clamp(radius, 0.0, minHalf);
    if (clampedCorner < bezelWidth) {
      float turnRadius = min(max(clampedCorner, bezelWidth), minHalf);
      vec2 localRel = (deformedFragPos - lensCenter) * ((isPressed > 0.5) ? 1.03 : 1.0);
      vec2 qTurn = abs(localRel) - halfSize + vec2(turnRadius);
      vec2 signRel = vec2(localRel.x >= 0.0 ? 1.0 : -1.0, localRel.y >= 0.0 ? 1.0 : -1.0);
      vec2 turnedDir = (qTurn.x > 0.0 && qTurn.y > 0.0)
          ? signRel * normalize(qTurn)
          : (qTurn.x > qTurn.y ? vec2(signRel.x, 0.0) : vec2(0.0, signRel.y));
      float turnBlend = clamp((bezelWidth - clampedCorner) / max(bezelWidth, 1.0), 0.0, 1.0);
      vec2 mixedGrad = mix(grad2D, turnedDir, turnBlend);
      float mixedLen = length(mixedGrad);
      bevelGrad2D = mixedLen > 1e-4 ? mixedGrad / mixedLen : grad2D;
    }
  }

  vec3 normal = optInMaterial
      ? normalize(vec3(bevelGrad2D * clampedSlope, 1.0))
      : normalize(vec3(grad2D * min(xySlope, 2.2), 1.0));

  // 4. Snell's Law Bevel Refraction with Ray-Height Scaling
  float optInIor = uLiquidOptics.z > 0.05 ? clamp(uLiquidOptics.z, 1.0, 2.4) : 1.50;
  float baseIor = optInMaterial ? optInIor : 1.520;
  vec3 refr = refract(vec3(0.0, 0.0, -1.0), normal, 1.0 / baseIor);
  float baseThickness = (materialVariant > 1.5 ? 22.0 : 28.0) + thickBoost * 14.0 + edgeIntensity * 90.0 + rimIntensity * 36.0;
  float surfaceHeight = (baseThickness + (distFromEdge > bezelWidth ? flatHeight * bezelWidth : profileHeight * bezelWidth)) *
      (1.0 + cornerBoost * 0.65) * pressBoost;
  float opticalThickness = (24.0 + edgeIntensity * 340.0 + rimIntensity * 130.0) *
      (1.0 + cornerBoost * 2.0) * pressBoost;
  vec2 rayDisplacementPx = optInMaterial
      ? ((refr.xy / max(-refr.z, 0.0001)) * surfaceHeight)
      : (refr.xy * opticalThickness);

  vec2 rippleOffset = vec2(
    sin(uv.x * 20.0 + uv.y * 8.0) * rippleEffect * 0.004 * r,
    cos(uv.y * 20.0 - uv.x * 8.0) * rippleEffect * 0.004 * r
  );
  float centerShift = (warpFlag > 0.5)
      ? (optInMaterial
          ? (0.012 + baseIntensity * 0.4) * (1.0 - bezelProgress)
          : (0.045 + baseIntensity * 1.8) * (1.0 - r))
      : 0.0;
  vec2 toLens = (fragPos - lensCenter) / max(uSurfaceSize, vec2(1.0));
  // Move only the locally pulled pixels with the jelly.  This is a bounded
  // optical shift, rather than a transform of the whole surface.
  vec2 uvG = clamp(uv + deformationShift / max(uSurfaceSize, vec2(1.0)) * 0.72 +
    rayDisplacementPx / uSurfaceSize - toLens * centerShift + rippleOffset, 0.002, 0.998);
  // Navigation lenses can magnify the icons directly beneath the selected
  // capsule. Keep this opt-in and bounded: the layout quad never moves and
  // the legacy material remains exactly at 1.0.
  float magnification = clamp(uMagnification, 1.0, 1.35);
  if (magnification > 1.0001) {
    vec2 lensUv = lensCenter / max(uSurfaceSize, vec2(1.0));
    uvG = clamp(uvG - (uvG - lensUv) * (1.0 - 1.0 / magnification), 0.002, 0.998);
  }

  float baseDisp = (!optInMaterial || uLiquidOptics.z <= 0.05 || uLiquidOptics.w < -0.5)
      ? (materialVariant > 1.5 ? 0.055 : 0.036)
      : clamp(uLiquidOptics.w, 0.0, 0.35);
  float iorGate = clamp((baseIor - 1.0) * 4.0, 0.0, 1.0);
  float iorDispersion = (baseDisp * iorGate) / (1.0 + uBlur * 0.085);
  vec3 refrR = refract(vec3(0.0, 0.0, -1.0), normal, 1.0 / (baseIor + iorDispersion));
  vec3 refrB = refract(vec3(0.0, 0.0, -1.0), normal, 1.0 / max(baseIor - iorDispersion, 1.0));
  vec2 refrDispBase = refr.xy / max(-refr.z, 0.0001);
  vec2 dispDeltaR = ((refrR.xy / max(-refrR.z, 0.0001)) - refrDispBase) * surfaceHeight / uSurfaceSize;
  vec2 dispDeltaB = ((refrB.xy / max(-refrB.z, 0.0001)) - refrDispBase) * surfaceHeight / uSurfaceSize;

  vec3 glassColor;
  if (!optInMaterial) {
    // Legacy five-tap path. Keep this byte-for-byte equivalent for variant 0.
    vec2 blurStep = vec2(uBlur * 0.56 / uSurfaceSize.x, uBlur * 0.48 / uSurfaceSize.y);
    glassColor = texture(uTexture, uvG).rgb * 0.36 +
                 texture(uTexture, clamp(uvG + vec2( blurStep.x,  blurStep.y), 0.002, 0.998)).rgb * 0.16 +
                 texture(uTexture, clamp(uvG + vec2(-blurStep.x,  blurStep.y), 0.002, 0.998)).rgb * 0.16 +
                 texture(uTexture, clamp(uvG + vec2( blurStep.x, -blurStep.y), 0.002, 0.998)).rgb * 0.16 +
                 texture(uTexture, clamp(uvG + vec2(-blurStep.x, -blurStep.y), 0.002, 0.998)).rgb * 0.16;
  } else if (materialVariant < 1.5) {
    /* pocket-preblur-capable */
    // Regular uses a low-discrepancy disk instead of a Cartesian grid. When
    // the host pre-blurs the backdrop texture (uBlur == 0), per-channel IOR
    // samples read the smooth Gaussian field directly; when uBlur > 0.5 (e.g.,
    // deformed/flex surfaces or fallback), normalized smooth Gaussian radial
    // weights across the 48 golden-angle taps dissolve sharp text without a
    // center echo spike.
    if (uBlur <= 0.001) {
      if (distFromEdge < bezelWidth) {
        vec2 dispSpanPx = (dispDeltaR - dispDeltaB) * uSurfaceSize;
        glassColor = dot(dispSpanPx, dispSpanPx) >= 0.09
            ? sampleSpectrum7(uvG, dispDeltaR, dispDeltaB)
            : vec3(
                sampleChannelR(uvG + dispDeltaR),
                texture(uTexture, uvG).g,
                sampleChannelB(uvG + dispDeltaB)
              );
      } else {
        glassColor = texture(uTexture, uvG).rgb;
      }
    } else {
      vec2 blurStep = vec2(
        uBlur * 0.78 / uSurfaceSize.x,
        uBlur * 0.68 / uSurfaceSize.y
      );
      vec3 accumulated = texture(uTexture, uvG).rgb * 0.0352;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.113, 0.036), 0.002, 0.998)).rgb * 0.0344;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.186, 0.086), 0.002, 0.998)).rgb * 0.0337;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.102, -0.244), 0.002, 0.998)).rgb * 0.0330;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.106, 0.295), 0.002, 0.998)).rgb * 0.0323;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.314, -0.166), 0.002, 0.998)).rgb * 0.0316;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.380, -0.100), 0.002, 0.998)).rgb * 0.0310;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.231, 0.359), 0.002, 0.998)).rgb * 0.0303;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.077, -0.452), 0.002, 0.998)).rgb * 0.0297;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.386, 0.299), 0.002, 0.998)).rgb * 0.0291;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.514, 0.042), 0.002, 0.998)).rgb * 0.0285;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.369, -0.398), 0.002, 0.998)).rgb * 0.0279;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.003, 0.568), 0.002, 0.998)).rgb * 0.0273;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.397, -0.439), 0.002, 0.998)).rgb * 0.0268;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.612, 0.057), 0.002, 0.998)).rgb * 0.0262;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.508, 0.385), 0.002, 0.998)).rgb * 0.0257;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.119, -0.648), 0.002, 0.998)).rgb * 0.0251;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.362, 0.576), 0.002, 0.998)).rgb * 0.0246;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.675, -0.186), 0.002, 0.998)).rgb * 0.0241;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.641, -0.328), 0.002, 0.998)).rgb * 0.0236;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.258, 0.693), 0.002, 0.998)).rgb * 0.0231;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.285, -0.702), 0.002, 0.998)).rgb * 0.0226;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.701, 0.333), 0.002, 0.998)).rgb * 0.0221;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.759, 0.233), 0.002, 0.998)).rgb * 0.0217;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.411, -0.700), 0.002, 0.998)).rgb * 0.0212;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.173, 0.810), 0.002, 0.998)).rgb * 0.0208;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.689, -0.490), 0.002, 0.998)).rgb * 0.0203;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.855, -0.106), 0.002, 0.998)).rgb * 0.0199;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.570, 0.668), 0.002, 0.998)).rgb * 0.0195;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.032, -0.893), 0.002, 0.998)).rgb * 0.0191;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.638, 0.648), 0.002, 0.998)).rgb * 0.0187;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.923, -0.048), 0.002, 0.998)).rgb * 0.0183;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.725, -0.598), 0.002, 0.998)).rgb * 0.0179;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.133, 0.945), 0.002, 0.998)).rgb * 0.0145;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.549, -0.799), 0.002, 0.998)).rgb * 0.0138;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.958, 0.222), 0.002, 0.998)).rgb * 0.0132;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.869, 0.491), 0.002, 0.998)).rgb * 0.0126;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.313, -0.962), 0.002, 0.998)).rgb * 0.0120;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.424, 0.933), 0.002, 0.998)).rgb * 0.0114;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.956, -0.407), 0.002, 0.998)).rgb * 0.0109;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.992, -0.350), 0.002, 0.998)).rgb * 0.0104;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.501, 0.940), 0.002, 0.998)).rgb * 0.0099;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.269, -1.045), 0.002, 0.998)).rgb * 0.0094;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.915, 0.596), 0.002, 0.998)).rgb * 0.0090;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-1.089, 0.180), 0.002, 0.998)).rgb * 0.0086;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.689, -0.879), 0.002, 0.998)).rgb * 0.0082;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(0.086, 1.126), 0.002, 0.998)).rgb * 0.0078;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(-0.833, -0.780), 0.002, 0.998)).rgb * 0.0074;
      accumulated += texture(uTexture, clamp(uvG + blurStep * vec2(1.154, 0.013), 0.002, 0.998)).rgb * 0.0049;
      glassColor = accumulated;
      if (uBlur <= 3.0 && distFromEdge < bezelWidth) {
        float dispBlend = (1.0 - bezelProgress) / (1.0 + uBlur * 0.45);
        vec3 sharpRef = texture(uTexture, uvG).rgb;
        glassColor.r += (sampleChannelR(uvG + dispDeltaR) - sharpRef.r) * dispBlend;
        glassColor.b += (sampleChannelB(uvG + dispDeltaB) - sharpRef.b) * dispBlend;
      }
    }
  } else {
    // Clear keeps the lighter 13-tap bounded path. It preserves a sharper
    // local background than regular while avoiding the legacy ghosting.
    if (uBlur <= 0.001) {
      // Clear foreground lenses have zero frost; integrate 7 spectral samples
      // along the bevel dispersion vector so crisp icons/edges split smoothly.
      if (distFromEdge < bezelWidth) {
        vec2 dispSpanPx = (dispDeltaR - dispDeltaB) * uSurfaceSize;
        glassColor = dot(dispSpanPx, dispSpanPx) >= 0.09
            ? sampleSpectrum7(uvG, dispDeltaR, dispDeltaB)
            : vec3(
                sampleChannelR(uvG + dispDeltaR),
                texture(uTexture, uvG).g,
                sampleChannelB(uvG + dispDeltaB)
              );
      } else {
        glassColor = texture(uTexture, uvG).rgb;
      }
    } else {
      vec2 blurStep = vec2(
        uBlur * 0.24 / uSurfaceSize.x,
        uBlur * 0.20 / uSurfaceSize.y
      );
      vec3 center = texture(uTexture, uvG).rgb * 0.20;
      vec3 cardinal = (
        texture(uTexture, clamp(uvG + vec2( blurStep.x, 0.0), 0.002, 0.998)).rgb +
        texture(uTexture, clamp(uvG + vec2(-blurStep.x, 0.0), 0.002, 0.998)).rgb +
        texture(uTexture, clamp(uvG + vec2(0.0,  blurStep.y), 0.002, 0.998)).rgb +
        texture(uTexture, clamp(uvG + vec2(0.0, -blurStep.y), 0.002, 0.998)).rgb
      ) * 0.10;
      vec3 diagonal = (
        texture(uTexture, clamp(uvG + vec2( blurStep.x,  blurStep.y), 0.002, 0.998)).rgb +
        texture(uTexture, clamp(uvG + vec2(-blurStep.x,  blurStep.y), 0.002, 0.998)).rgb +
        texture(uTexture, clamp(uvG + vec2( blurStep.x, -blurStep.y), 0.002, 0.998)).rgb +
        texture(uTexture, clamp(uvG + vec2(-blurStep.x, -blurStep.y), 0.002, 0.998)).rgb
      ) * 0.06;
      vec3 outerCardinal = (
        texture(uTexture, clamp(uvG + vec2(2.0 * blurStep.x, 0.0), 0.002, 0.998)).rgb +
        texture(uTexture, clamp(uvG + vec2(-2.0 * blurStep.x, 0.0), 0.002, 0.998)).rgb +
        texture(uTexture, clamp(uvG + vec2(0.0,  2.0 * blurStep.y), 0.002, 0.998)).rgb +
        texture(uTexture, clamp(uvG + vec2(0.0, -2.0 * blurStep.y), 0.002, 0.998)).rgb
      ) * 0.04;
      glassColor = center + cardinal + diagonal + outerCardinal;
      if (uBlur <= 3.0 && distFromEdge < bezelWidth) {
        float dispBlend = (1.0 - bezelProgress) / (1.0 + uBlur * 0.45);
        vec3 sharpRef = texture(uTexture, uvG).rgb;
        vec2 dispSpanPx = (dispDeltaR - dispDeltaB) * uSurfaceSize;
        vec3 specSample = dot(dispSpanPx, dispSpanPx) >= 0.09
            ? sampleSpectrum7(uvG, dispDeltaR, dispDeltaB)
            : vec3(sampleChannelR(uvG + dispDeltaR), sharpRef.g, sampleChannelB(uvG + dispDeltaB));
        glassColor += (specSample - sharpRef) * dispBlend;
      }
    }
  }

  vec3 refractedColor = glassColor;

  // ============================================================================
  // 5. Vibrancy, Tint, Luminance-Gated Edge Reflection & Dual-Opposite Rim
  // ============================================================================
  if (!optInMaterial) {
    glassColor = mix(glassColor, vec3(0.96, 0.97, 1.0), 0.14 + tintOpacity * 0.22);
    glassColor = mix(glassColor, uMaterial.yzw, clamp(uMaterial.x, 0.0, 1.0));

    // Legacy Soft Inner Bevel Cushion Glow (`distFromEdge` 1.2px .. 12px)
    float innerCushion = exp(-max(0.0, distFromEdge - 1.2) / 6.2) * 0.16;
    glassColor += vec3(innerCushion);

    // Legacy Specular Rim
    float rimBand = exp(-pow((distFromEdge - 1.0) / 0.68, 2.0));
    vec2 lightDirTL = normalize(vec2(-0.65, -0.76));
    vec2 lightDirBR = normalize(vec2( 0.65,  0.76));
    vec2 lightDirBL = normalize(vec2(-0.78,  0.62));
    float dirTL = pow(max(dot(grad2D, lightDirTL), 0.0), 1.6) * 0.56;
    float dirBR = pow(max(dot(grad2D, lightDirBR), 0.0), 2.0) * 0.40;
    float dirBL = pow(max(dot(grad2D, lightDirBL), 0.0), 2.0) * 0.34;
    float rimHighlight = rimBand * (0.22 + dirTL + dirBR + dirBL);
    glassColor += vec3(rimHighlight);
  } else {
    float vibrancyGate = clamp(uMaterial.x * 4.5 + uBlur * 0.15 + (1.0 - bezelProgress) * 0.45, 0.0, 1.0);
    float satBoost = mix(1.0, materialVariant < 1.5 ? 1.14 : 1.08, vibrancyGate);
    float luma = dot(glassColor, vec3(0.2126, 0.7152, 0.0722));
    glassColor = clamp(mix(vec3(luma), glassColor, satBoost), 0.0, 1.0);
    glassColor = mix(glassColor, uMaterial.yzw, clamp(uMaterial.x, 0.0, 1.0));

    // Subtle grazing Fresnel lift strictly inside the bevel meniscus
    // (multiply+sqrt chain replaces fractional `pow()` in the hot optical loop)
    if (distFromEdge < bezelWidth) {
      float fresnelBase = clamp(1.0 - profileHeight, 0.0, 1.0);
      float fb2 = fresnelBase * fresnelBase;
      float fresnel = fresnelBase > 1e-5
          ? mix(fb2, fb2 * sqrt(fresnelBase), 0.4)
          : 0.0;
      glassColor += vec3(0.97, 0.985, 1.0) * (fresnel * (materialVariant > 1.5 ? 0.045 : 0.035));
    }

    // Pointer-tracked radial press illumination (0kzh/glisse press.ts & styles.css):
    // When pressed, `uDeformation.xy` supplies the touch anchor relative to `lensCenter`,
    // lighting up the glass directly beneath the finger and following drags.
    if (isPressed > 0.5) {
      vec2 pointerLocal = (fragPos - lensCenter) - uDeformation.xy;
      float pressGlowRadius = max(72.0, max(halfSize.x, halfSize.y) * 1.35);
      float normDist = length(pointerLocal) / pressGlowRadius;
      float radialGlow = exp(-normDist * normDist * 1.85);
      glassColor += vec3(0.98, 0.99, 1.0) * (radialGlow * (materialVariant > 1.5 ? 0.13 : 0.10));
    }

    float lightMagSq = dot(uLiquidLight.xy, uLiquidLight.xy);
    vec2 lightDir = lightMagSq >= 0.01
        ? normalize(uLiquidLight.xy)
        : normalize(vec2(-0.70710678, -0.70710678));
    vec2 mirroredLightDir = -lightDir;
    float dotPrimary = max(dot(grad2D, lightDir), 0.0);
    float dotOpposite = max(dot(grad2D, mirroredLightDir), 0.0);

    float specularFeatherPx = 1.0;
    float specularOuterMask = 1.0 - smoothstep(0.0, specularFeatherPx, d);

    // Soft inner bevel lip glow inside lit edges (0kzh/glisse optics.ts `glow`)
    float glowReach = clamp(minHalf * 0.13, 2.5, 5.8);
    if (distFromEdge < glowReach) {
      float glowT = 1.0 - distFromEdge / glowReach;
      float glowDir = max(dotPrimary, 0.55 * dotOpposite);
      float innerLipGlow = glowT * glowT * glowDir * (materialVariant > 1.5 ? 0.052 : 0.068);
      glassColor += vec3(0.98, 0.99, 1.0) * (innerLipGlow * specularOuterMask);
    }

    // Luminance-gated environment edge reflection + iOS 26.1 3x-measured bowed
    // corner-widened rim (`RIM_WIDTH = 1.22`, `sqrt(max(1, facing))`, `1 - along^1.5`)
    float baseRimWidthPx = materialVariant > 1.5 ? 1.22 : 1.30;
    float cornerFacing = max(dotPrimary, dotOpposite) * 1.41421356;
    float rimWidthPx = baseRimWidthPx * sqrt(max(1.0, cornerFacing));
    float specularInnerMask = 1.0 - smoothstep(rimWidthPx, rimWidthPx + specularFeatherPx, distFromEdge);
    float rimBandMask = specularOuterMask * specularInnerMask;
    if (rimBandMask > 0.001) {
      float reflectionOffset = materialVariant > 1.5 ? 16.0 : 18.0;
      vec2 reflectedUv = clamp(uv + grad2D * reflectionOffset / max(uSurfaceSize, vec2(1.0)), 0.002, 0.998);
      vec3 reflectedColor = texture(uTexture, reflectedUv).rgb;
      float refractedLuma = dot(refractedColor, vec3(0.2126, 0.7152, 0.0722));
      float reflectedLuma = dot(reflectedColor, vec3(0.2126, 0.7152, 0.0722));
      float reflectionPresence = smoothstep(0.20, 0.85, reflectedLuma);
      float refractionAcceptance = 1.0 - smoothstep(0.35, 0.85, refractedLuma);
      float reflectionBlend = reflectionPresence * refractionAcceptance;
      vec3 edgeSpecularColor = mix(refractedColor, reflectedColor, reflectionBlend);

      float along = clamp(distFromEdge / max(rimWidthPx, specularFeatherPx), 0.0, 1.0);
      float bowedProfile = max(1.0 - along * sqrt(along), 0.0);
      float primaryStrength = bowedProfile;
      float oppositeStrength = bowedProfile * (materialVariant > 1.5 ? 0.65 : 0.75);
      float specSharpMix = materialVariant > 1.5 ? 0.72 : 0.36;
      float dp2 = dotPrimary * dotPrimary;
      float do2 = dotOpposite * dotOpposite;
      float sharpPrimary = dotPrimary > 1e-5 ? mix(dp2, dp2 * sqrt(dotPrimary), specSharpMix) : 0.0;
      float sharpOpposite = dotOpposite > 1e-5 ? mix(do2, do2 * sqrt(dotOpposite), specSharpMix) : 0.0;
      float sidePrimary = clamp(dotPrimary * 1.41421356, 0.0, 1.0);
      float sideOpposite = clamp(dotOpposite * 1.41421356, 0.0, 1.0);
      float primaryLobe = mix(sharpPrimary, sidePrimary * sidePrimary, 0.34);
      float oppositeLobe = mix(sharpOpposite, sideOpposite * sideOpposite, 0.30);
      float primarySpec = clamp(primaryLobe * primaryStrength, 0.0, 1.0);
      float oppositeSpec = clamp(oppositeLobe * oppositeStrength, 0.0, 1.0);
      float combinedRimSpec = clamp((primarySpec + oppositeSpec) * rimBandMask, 0.0, 1.0);
      float whiteSpecOpacity = (lightMagSq >= 0.01 && uLiquidLight.z >= 0.0)
          ? clamp(uLiquidLight.z, 0.0, 1.0)
          : (materialVariant > 1.5 ? 0.50 : 0.56);
      glassColor = mix(glassColor, edgeSpecularColor, combinedRimSpec);
      glassColor += vec3(1.0) * (combinedRimSpec * whiteSpecOpacity);
    }
  }

  // D) Clean Hairline Micro-Contour (eliminates dirty gray borders in light mode)
  float outerContourStrength = optInMaterial
      ? (materialVariant > 1.5 ? 0.030 : 0.040)
      : 0.42;
  float outerDarkContour = exp(-pow((d + 0.15) / (optInMaterial ? 0.42 : 0.52), 2.0)) * outerContourStrength;
  glassColor *= (1.0 - outerDarkContour);

  // Anti-aliased silhouette blend with background
  float edgeAA = 1.0 - smoothstep(-0.45, 0.55, d);
  fragColor = vec4(mix(rawBg, clamp(glassColor, 0.0, 1.0), edgeAA * surfaceOpacity), 1.0);
  }
}

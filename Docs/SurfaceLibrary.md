# Atelier surface library

[Surface atlas](../ProCAD/ProVision/Surfaces.png) generated with the built-in imagegen tool. This is a visualization aid. It does not represent a vendor sample or promise an exact color match.

## Original prompt

```text
Use case: product-mockup
Asset type: a single square PBR albedo texture atlas used in native 3D architectural rendering. Produce high-resolution 2048 x 2048 if available.
Exact composition: a mathematical 2 by 2 grid of four completely flat, straight-on, ultra-real photographic material scans. The vertical and horizontal division should be exactly at the center. Each equal-sized quadrant is entirely filled to its edges by one contiguous texture. No visible grid lines, no border or gutter, no text, no labels. All four touch seamlessly along the straight central dividing axes. No perspective, no objects of any kind, no shadow, no reflection, perfectly even diffuse scan lighting, no color casts.
Upper left: elegant pale warm European white oak, honey beige natural rift sawn grain, the grain runs left to right horizontally. Single seamless uncut plank face with fine authentic pores.
Upper right: deep warm chocolate American walnut wood with rich close grain running horizontally left to right. Fine satin detail. No seams or boards.
Lower left: premium white Calacatta marble, white ivory background with irregular fine gray fractured diagonal veins and a few thicker varied gray clusters, true natural Italian stone slab. Spacious white negative areas.
Lower right: dark charcoal black soapstone with delicate fine white branching veins and subtle muted graphite tonal mottling, realistic natural stone surface.
Each material should read distinctly at small scale. No decoration, lettering, bevels, perspective, cast shadows, metallic highlights or other artifacts. Only the four full-bleed, square, flush albedo texture scans.
```

## Garden panorama

[Garden.png](../ProCAD/ProVision/Garden.png) is an illustrative outdoor environment for lighting, reflections and window views. The built-in imagegen tool created the image with the following prompt. Neither the building geometry nor the room renderings are generated images.

```text
Use case: photorealistic-natural
Asset type: 2:1 equirectangular 360-degree natural garden environment albedo and lighting panorama for architectural windows and reflections in a real-time renderer.
A quiet modern Southern California residential garden on a clear spring morning, eye level 1.6 m in the center of a broad pale cream limestone sun terrace. Exactly level horizon halfway up the image. Low manicured grasses, olive trees with beautiful dappled, silvery-green foliage, a low warm stucco garden wall behind the plants, a few tall elegant trees on either side, and soft green distant hills on the horizon. Natural California blue, airy sky filling the upper half with wispy high cloud streaks. Bright side lighting with soft leafy branch shadows on natural paving. Carefully expose for the garden, preserving highlights and organic textures.
Must be a complete lat-long panorama mapped to a sphere, 360 degrees horizontally and 180 degrees vertically, matching left and right edges, zenith sky at top, nadir paving ground at the bottom. Natural lens, neutral color grading, true-to-life scale, high resolution 2:1 wide. All plants are at least 7 metres from the camera. Not an aerial view. No architecture in the foreground, no furniture, pool, people, animals, cars, buildings, windows, framing, text or markings.
```

## Landscape and upholstery

[Grounds.png](../ProCAD/ProVision/Grounds.png) supplies illustrative texture samples for both the material chooser and the renderer. The imagegen prompt was as follows.

```text
Use case: photorealistic-natural
Asset type: one square, flat PBR albedo texture atlas of exactly four different architectural materials, prepared like actual texture scans. This is source texture data for a 3D renderer. Entire square filled edge to edge by a perfect 2-by-2 grid of four flush square swatches, split at exactly 50% horizontally and vertically. No grid lines, no gaps or borders. Maximum resolution. True orthographic overhead texture data, no tilt or perspective. Natural irregular surface variation at different scales. Fully even diffuse lighting everywhere, no directional shadows, gradients, vignetting, glare, depth blur, text or overlay. Every single swatch exactly square, flat and designed to tile. Extremely crisp fine grain and photographic surface detail at pixel scale.
Top left square depicts a 95 cm wide patch of lush but realistic trimmed olive green fescue lawn from directly above with thousands of individual blades growing in different directions, subtle fresh and dried strands and a little thatch showing through. No flowers or objects. Neutral natural color. Top right square is a 60 cm wide swatch of warm deep brown fresh wood bark mulch, small uneven splintered pieces of varying medium sizes and orientations. Bottom left square is a 55 cm wide swatch of very closely packed small ivory, light gray and pale taupe pea gravel, many little real individual stones in different orientations. No large rocks. Bottom right square is a 22 cm wide swatch of oatmeal-beige matte linen upholstery fabric with a clear irregular plain weave of beige and cream threads, perfectly flat. Avoid folds, patterns, spots, visible seams and large details. No frames, no labels, no typography, no human or animals.
```

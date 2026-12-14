# ProCAD skyline P

[See the finished icon returned by macOS](../Examples/ProCAD.png). The [Skyline photograph](../ProCAD/ProVision/Skyline.png) and [Icon Composer image layer](../ProCAD/ProCAD.icon/Assets/Facade.png) are byte-identical copies of the supplied Futuristic Skyline P Logo PNG. Their SHA-256 is `3849a97d21253929d4f389a3549057a20e7ec210766ebe944c3a8faf73ec2713`. The launch shader samples the supplied photo directly, using its silhouette to omit the black matte from the paper.

The [native icon file](../ProCAD/ProCAD.icon/icon.json) positions the 1254-pixel image with a 0.967 scale and a 10-point horizontal, 1-point vertical correction. This crops the exterior matte and carries the skyline to the system mask. The image is fully opaque, with no second inset tile, translucency or specular layer. Xcode compiles both the asset catalog representation and the fallback ProCAD.icns.

Review changes using [Apple Icon Composer](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer). Check the compiled app using NSWorkspace as well as the standalone artwork. Only the former exercises the built bundle's icon lookup and mask.


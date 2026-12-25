# AtlasDrive renderer

The offline WebGL bundle uses Three.js 0.187.0 and its RoundedBoxGeometry add-on.
The MIT license ships in Resources/AtlasDrive/Three-LICENSE.txt.

To reproduce three.min.js, run these commands from the repository root with Node.js and npm.

    npm install --prefix .build/atlas-gl --no-save three@0.187.0 esbuild@0.28.2
    cp VenusTools/Tools/atlas/ThirdParty/three-entry.js .build/atlas-gl/vendor.js
    .build/atlas-gl/node_modules/.bin/esbuild .build/atlas-gl/vendor.js --bundle --minify --format=iife --global-name=THREE --outfile=VenusTools/Tools/atlas/Resources/AtlasDrive/three.min.js
    cp .build/atlas-gl/node_modules/three/LICENSE VenusTools/Tools/atlas/Resources/AtlasDrive/Three-LICENSE.txt
    node --test Tests/AtlasDrive/route.test.cjs

The standalone HTML page opens in simulation mode. On iOS, the native view explicitly selects the mode at document start. A live session waits for a matched route and never falls back to synthetic data.

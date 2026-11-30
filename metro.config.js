const { getDefaultConfig, mergeConfig } = require('@react-native/metro-config');
const path = require('node:path');

/**
 * Metro configuration
 * https://reactnative.dev/docs/metro
 *
 * @type {import('@react-native/metro-config').MetroConfig}
 */
const localKit = process.env.PONTI_RNKIT_PATH;
const kitRoot = localKit && path.resolve(localKit);
const config = kitRoot ? {
  watchFolders: [kitRoot],
  resolver: {
    resolveRequest(context, moduleName, platform) {
      if (context.originModulePath.startsWith(kitRoot + path.sep) && /^(react|react-native|react-native-reanimated|@shopify\/react-native-skia|@babel\/runtime)(\/|$)/.test(moduleName)) {
        return context.resolveRequest({ ...context, originModulePath: path.join(__dirname, 'index.js') }, moduleName, platform);
      }
      if (context.dev && (moduleName === '@ponti-studios/rnkit' || moduleName === '@ponti-studios/rnkit/motion')) {
        const entry = moduleName.endsWith('/motion') ? 'motion.ts' : 'index.ts';
        return context.resolveRequest(context, path.join(kitRoot, 'src', entry), platform);
      }
      return context.resolveRequest(context, moduleName, platform);
    },
  },
} : {};

module.exports = mergeConfig(getDefaultConfig(__dirname), config);

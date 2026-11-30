module.exports = {
  preset: '@react-native/jest-preset',
  testPathIgnorePatterns: ['/node_modules/', '/StillCore/', '/ios/'],
  transformIgnorePatterns: [
    'node_modules/(?!(react-native|@react-native(?:-.+)?|react-native-reanimated|react-native-worklets|@ponti-studios/rnkit)/)',
  ],
  setupFiles: ['<rootDir>/jest.setup.js'],
  moduleNameMapper: {
    '^@babel/runtime/(.*)$': '<rootDir>/node_modules/@babel/runtime/$1',
    '^react$': '<rootDir>/node_modules/react',
    '^react/(.*)$': '<rootDir>/node_modules/react/$1',
    '^react-native$': '<rootDir>/node_modules/react-native',
  },
  resolver: 'react-native-reanimated/jest/resolver',
};

// The mock API's two accounts, shared by e2e/mock-api.ts and the tests.

/** Email + password and Apple; streams from the seeded phone; owns most seeded frames. */
export const MAYA = {
  id: "4c2f8f8e-1b8a-4f5e-9d3a-6f0b2a1c9e11",
  email: "maya@example.com",
  name: "Maya",
} as const;

/** Apple only, email hidden; no phone streaming. */
export const KARIM = {
  id: "9a1d3e55-7c42-4b8f-a0e6-2d5f8c3b7a22",
  email: null,
  name: "Karim",
} as const;

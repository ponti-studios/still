import { fromPossession, toPossessionPayload } from '../src/core/mapping';
import { deleteStoredPhoto, photoFilename, photoUploadOp, removePhotoBackground, savePhoto } from '../src/core/photos';
import type { ApiPossession } from '../src/core/apiTypes';

const mockSave = jest.fn();
const mockDelete = jest.fn();
const mockCutout = jest.fn();
jest.mock('../src/platform/NativeStill', () => ({
  NativeStill: () => ({
    savePhoto: (...args: unknown[]) => mockSave(...args),
    deletePhoto: (...args: unknown[]) => mockDelete(...args),
    removeBackground: (...args: unknown[]) => mockCutout(...args),
  }),
}));

const possession = (metadata: Record<string, unknown>): ApiPossession => ({
  id: 'p1', name: 'Lamp', category: 'home', status: 'owned', isArchived: false,
  acquiredDate: null, priceCents: 1200, currencyCode: 'GBP',
  containerId: null, metadata, createdAt: '2025-01-10T00:00:00Z',
});

describe('item photos', () => {
  beforeEach(() => {
    mockSave.mockReset();
    mockDelete.mockReset();
    mockCutout.mockReset();
  });

  it('names stored photos by mimetype', () => {
    expect(photoFilename('image/jpeg')).toMatch(/^item-photo-\d+\.jpg$/);
    expect(photoFilename('image/png')).toMatch(/^item-photo-\d+\.png$/);
    expect(photoFilename('image/heic')).toMatch(/^item-photo-\d+\.jpg$/);
  });

  it('saves through the bridge and returns the stored file URI', async () => {
    mockSave.mockResolvedValue('file:///stored/item-photo-1.jpg');
    await expect(savePhoto('file:///tmp/x.jpg', 'image/jpeg')).resolves.toBe('file:///stored/item-photo-1.jpg');
    expect(mockSave).toHaveBeenCalledWith('file:///tmp/x.jpg', expect.stringMatching(/^item-photo-\d+\.jpg$/));
  });

  it('rejects a stored value that is not a local file', async () => {
    mockSave.mockResolvedValue('https://cdn/x.jpg');
    await expect(savePhoto('file:///tmp/x.jpg', 'image/jpeg')).rejects.toThrow('could not be kept');
  });

  it('deletes stored files but leaves remote URLs alone', async () => {
    mockDelete.mockResolvedValue(null);
    await deleteStoredPhoto('file:///stored/item-photo-1.jpg');
    expect(mockDelete).toHaveBeenCalledWith('file:///stored/item-photo-1.jpg');
    await deleteStoredPhoto('https://cdn/x.jpg');
    expect(mockDelete).toHaveBeenCalledTimes(1);
  });

  it('swallows deletion failures', async () => {
    mockDelete.mockRejectedValue(new Error('gone'));
    await expect(deleteStoredPhoto('file:///stored/x.jpg')).resolves.toBeUndefined();
  });

  it('takes the cutout URI the bridge resolves', async () => {
    mockCutout.mockResolvedValue('file:///stored/item-photo-1-cutout.png');
    await expect(removePhotoBackground('file:///stored/item-photo-1.jpg')).resolves.toBe(
      'file:///stored/item-photo-1-cutout.png',
    );
    expect(mockCutout).toHaveBeenCalledWith('file:///stored/item-photo-1.jpg');
  });

  it('rejects a cutout that is not a local file', async () => {
    mockCutout.mockResolvedValue('https://cdn/x.png');
    await expect(removePhotoBackground('file:///stored/x.jpg')).rejects.toThrow('No clear subject');
  });

  it('passes bridge failures through with their message', async () => {
    mockCutout.mockRejectedValue(new Error('No clear subject was found. Try another backdrop.'));
    await expect(removePhotoBackground('file:///stored/x.jpg')).rejects.toThrow('Try another backdrop.');
  });

  it('reads the photo from possession metadata', () => {
    expect(fromPossession(possession({ imageUrl: 'file:///stored/x.jpg' }))).toMatchObject({
      imageUrl: 'file:///stored/x.jpg',
    });
    expect(fromPossession(possession({}))).not.toHaveProperty('imageUrl');
    expect(fromPossession(possession({ imageUrl: 42 }))).not.toHaveProperty('imageUrl');
  });

  it('keeps a picked photo out of the possession payload (it goes as its own photo op)', () => {
    expect(toPossessionPayload({ imageUrl: 'file:///stored/x.jpg' })).toEqual({});
    expect(toPossessionPayload({ vendor: 'Ikea', imageUrl: 'file:///stored/x.jpg' })).toEqual({
      metadata: { vendor: 'Ikea' },
    });
  });

  it('removes the photo when the key is explicitly undefined', () => {
    const patch: { imageUrl?: string } = { imageUrl: undefined };
    expect(toPossessionPayload(patch)).toEqual({ metadata: { imageUrl: null } });
  });

  it('never writes a server photo URL back into metadata', () => {
    expect(toPossessionPayload({ imageUrl: 'https://r2/x.jpg?signed=1' })).toEqual({});
  });

  it('sends an empty vendor so a cleared one is saved', () => {
    expect(toPossessionPayload({ vendor: '' })).toEqual({ metadata: { vendor: '' } });
    expect(fromPossession(possession({ vendor: '' })).vendor).toBeUndefined();
  });

  it('leaves metadata alone when the photo is untouched', () => {
    expect(toPossessionPayload({ name: 'Lamp' })).toEqual({ name: 'Lamp' });
  });

  it('falls back to the server photo when there is no local file', () => {
    expect(fromPossession(possession({ serverPhoto: { url: 'https://r2/x.jpg', fileId: 'f1' } }))).toMatchObject({
      imageUrl: 'https://r2/x.jpg',
    });
  });

  it('prefers the on-device file over the server photo', () => {
    const item = fromPossession(
      possession({ imageUrl: 'file:///stored/x.jpg', serverPhoto: { url: 'https://r2/x.jpg', fileId: 'f1' } }),
    );
    expect(item.imageUrl).toBe('file:///stored/x.jpg');
  });

  it('builds the upload op from a stored file URI', () => {
    expect(photoUploadOp('p1', 'file:///stored/item-photo-1.jpg')).toEqual({
      entity: 'photo', kind: 'create', entityId: 'p1',
      payload: { localPath: '/stored/item-photo-1.jpg', mimetype: 'image/jpeg', name: 'item-photo-1.jpg' },
    });
    expect(photoUploadOp('p1', 'file:///stored/cut%20out.PNG').payload).toEqual({
      localPath: '/stored/cut out.PNG', mimetype: 'image/png', name: 'cut out.PNG',
    });
  });
});

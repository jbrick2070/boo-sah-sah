#import "FilmRayPass.h"
#include "RayOverlay.hpp"
@interface FilmRayPass (Construction)
- (instancetype)initWithCatalog:(std::shared_ptr<const boo::scene::Catalog>)catalog
                         device:(id<MTLDevice>)device
                      materials:(macfilm::rays::Materials)materials
                         raster:(NSURL *)raster
                           rays:(NSURL *)rays
                      assetRoot:(NSURL *)assetRoot
                     cityMotion:(BOOL)cityMotion
                          error:(NSError **)error;
@end

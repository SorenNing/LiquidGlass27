#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

@interface PSListController : UITableViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (void)reloadSpecifiers;
@property (nonatomic, strong) NSMutableArray *specifiers;
@end

@interface PSSpecifier : NSObject
- (id)propertyForKey:(NSString *)key;
@end

@interface LGPrefsRootController : PSListController
@end

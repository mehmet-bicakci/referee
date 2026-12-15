#import <Foundation/Foundation.h>

// Use only a ChatGPT access token with the direct plan grant. Completions run on main.
void ListPlanModels(NSString *token, void (^completion)(NSArray<NSDictionary *> *models, NSString *error));
void RunPlanModel(NSString *token, NSString *model, NSString *instructions, NSString *text,
                  void (^completion)(NSString *output, NSString *error));

//
//  ViewController.m
//  LocalBuildBall
//
#import "ViewController.h"
#import "AppDelegate.h"
#import "ServerClient.h"

@interface ViewController () <UITextFieldDelegate>
@property (nonatomic, strong) UITextField *serverField;
@property (nonatomic, strong) UILabel *statusLabel;
@end

@implementation ViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithWhite:0.96 alpha:1];

    CGFloat w = MIN(self.view.bounds.size.width - 40, 440);
    CGFloat x = (self.view.bounds.size.width - w) / 2.0;

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(x, 56, w, 34)];
    title.text = @"王者荣耀 · 悬浮球出装助手";
    title.font = [UIFont boldSystemFontOfSize:22];
    title.textColor = [UIColor labelColor];
    [self.view addSubview:title];

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(x, 98, w, 96)];
    hint.text = @"打开 App 一次后返回桌面，悬浮球即常驻全局。\n\n点球 →「抓取当前帧」上传到服务器自动识别我方/敌方英雄与装备；点球 →「退出」关闭。\n长按球 1 秒隐藏；隐藏后在屏幕正中心三连击唤回。";
    hint.font = [UIFont systemFontOfSize:13.5];
    hint.textColor = [UIColor secondaryLabelColor];
    hint.numberOfLines = 0;
    [self.view addSubview:hint];

    UILabel *serverTitle = [[UILabel alloc] initWithFrame:CGRectMake(x, 210, w, 24)];
    serverTitle.text = @"分析服务器地址（电脑局域网 IP + 端口）";
    serverTitle.font = [UIFont boldSystemFontOfSize:14];
    [self.view addSubview:serverTitle];

    self.serverField = [[UITextField alloc] initWithFrame:CGRectMake(x, 242, w, 44)];
    self.serverField.text = [ServerClient baseURL];
    self.serverField.borderStyle = UITextBorderStyleRoundedRect;
    self.serverField.keyboardType = UIKeyboardTypeURL;
    self.serverField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.serverField.placeholder = @"http://192.168.1.100:8000";
    [self.view addSubview:self.serverField];

    UIButton *save = [UIButton buttonWithType:UIButtonTypeSystem];
    save.frame = CGRectMake(x, 300, w, 44);
    save.backgroundColor = [UIColor systemBlueColor];
    save.layer.cornerRadius = 10;
    [save setTitle:@"保存服务器地址" forState:UIControlStateNormal];
    [save setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [save addTarget:self action:@selector(saveTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:save];

    UIButton *reveal = [UIButton buttonWithType:UIButtonTypeSystem];
    reveal.frame = CGRectMake(x, 356, w, 44);
    reveal.backgroundColor = [UIColor systemGreenColor];
    reveal.layer.cornerRadius = 10;
    [reveal setTitle:@"显示悬浮球" forState:UIControlStateNormal];
    [reveal setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [reveal addTarget:self action:@selector(revealTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:reveal];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectMake(x, 414, w, 40)];
    self.statusLabel.font = [UIFont systemFontOfSize:12.5];
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.numberOfLines = 0;
    [self.view addSubview:self.statusLabel];
}

- (void)saveTapped {
    [self.serverField resignFirstResponder];
    [ServerClient setBaseURL:self.serverField.text ?: @""];
    self.serverField.text = [ServerClient baseURL];
    self.statusLabel.text = [NSString stringWithFormat:@"已保存：%@", [ServerClient baseURL]];
}

- (void)revealTapped {
    AppDelegate *app = (AppDelegate *)[UIApplication sharedApplication].delegate;
    [app.ballController revealBall];
    self.statusLabel.text = @"悬浮球已显示，返回王者即可使用。";
}

@end

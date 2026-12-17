#import <Foundation/Foundation.h>
#pragma clang diagnostic ignored "-Wunused-variable"
#pragma clang diagnostic ignored "-Wunused-function"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <PhotosUI/PhotosUI.h>
#import <objc/runtime.h>
#import <substrate.h>

static BOOL gWaveGlow = YES;
static float gWaveSpeed = 3.0f;

static NSString *ffCustomImagePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/ff_bg.png"];
}

// ============================================================================
// WAVE TEXT
// ============================================================================
static void ApplyWaveToTitle(CATextLayer *textLayer, CAGradientLayer *grad, NSString *txt, CGFloat size, BOOL glow, float speed) {
    textLayer.string = txt;
    textLayer.fontSize = size;
    textLayer.alignmentMode = kCAAlignmentCenter;
    textLayer.contentsScale = [UIScreen mainScreen].scale;
    UIFont *font = [UIFont boldSystemFontOfSize:size];
    CGFontRef fRef = CGFontCreateWithFontName((__bridge CFStringRef)font.fontName);
    if (fRef) { textLayer.font = fRef; CGFontRelease(fRef); }

    grad.colors = @[
        (id)[UIColor colorWithRed:0.4 green:0.4 blue:0.9 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.85 green:0.5 blue:0.85 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.4 green:0.4 blue:0.9 alpha:1].CGColor
    ];
    grad.locations = @[@0.0, @0.5, @1.0];
    textLayer.mask = grad;

    if (glow) {
        textLayer.shadowColor = [UIColor colorWithRed:0.8 green:0.5 blue:1 alpha:1].CGColor;
        textLayer.shadowRadius = 8;
        textLayer.shadowOpacity = 1;
        textLayer.shadowOffset = CGSizeZero;
        CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"locations"];
        anim.fromValue = @[@-0.5, @0.0, @0.5];
        anim.toValue = @[@0.5, @1.0, @1.5];
        anim.duration = MAX(0.5, speed);
        anim.repeatCount = HUGE_VALF;
        [grad addAnimation:anim forKey:@"waveSweep"];
    } else {
        textLayer.shadowOpacity = 0;
        [grad removeAnimationForKey:@"waveSweep"];
    }
}

// ============================================================================
// DEMO OVERLAY
// ============================================================================
@interface SwiftDemoOverlay : UIView
@end

@implementation SwiftDemoOverlay
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
    }
    return self;
}
- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGContextClearRect(ctx, rect);
    CGContextSetStrokeColorWithColor(ctx, [UIColor redColor].CGColor);
    CGContextSetLineWidth(ctx, 2);
    CGContextStrokeRect(ctx, CGRectMake(rect.size.width/2 - 50, rect.size.height/2 - 80, 100, 160));
}
@end

// ============================================================================
// MENU UI
// ============================================================================
@interface SwiftMainMenu : UIView <PHPickerViewControllerDelegate>
@property (nonatomic, strong) UIView *bgView;
@property (nonatomic, strong) UIImageView *bgImage;
@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) CATextLayer *titleLayer;
@property (nonatomic, strong) CAGradientLayer *titleGrad;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) NSMutableArray<UIButton *> *tabBtns;
@property (nonatomic, assign) NSInteger activeTab;
@end

@implementation SwiftMainMenu

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:CGRectMake(0, 0, frame.size.width, frame.size.height)];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.layer.anchorPoint = CGPointMake(0, 0);
        self.layer.position = CGPointMake(frame.origin.x, frame.origin.y);
        self.transform = CGAffineTransformMakeScale(0.01, 0.01);
        self.alpha = 0;
        [self buildUI];
    }
    return self;
}

- (void)buildUI {
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    self.bgView = [[UIView alloc] initWithFrame:self.bounds];
    self.bgView.backgroundColor = [UIColor colorWithRed:0.07 green:0.05 blue:0.12 alpha:0.85];
    self.bgView.layer.cornerRadius = 18;
    self.bgView.clipsToBounds = YES;
    self.bgView.layer.borderWidth = 1.5;
    self.bgView.layer.borderColor = [UIColor colorWithRed:0.7 green:0.4 blue:1 alpha:0.5].CGColor;
    [self addSubview:self.bgView];

    self.bgImage = [[UIImageView alloc] initWithFrame:self.bgView.bounds];
    self.bgImage.contentMode = UIViewContentModeScaleAspectFill;
    self.bgImage.clipsToBounds = YES;
    [self.bgView addSubview:self.bgImage];
    [self reloadCustomBg];

    self.headerView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 80)];
    self.headerView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.3];
    [self.bgView addSubview:self.headerView];

    self.titleLayer = [CATextLayer layer];
    self.titleLayer.frame = CGRectMake(0, 10, w, 36);
    self.titleGrad = [CAGradientLayer layer];
    self.titleGrad.frame = self.titleLayer.bounds;
    [self.headerView.layer addSublayer:self.titleLayer];
    [self updateWaveTitle];

    CGFloat tw = w / 5.0;
    NSArray *titles = @[@"Func", @"ESP", @"Aim", @"Shield", @"Custom"];
    self.tabBtns = [NSMutableArray array];
    for (int i = 0; i < 5; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(i * tw, 52, tw, 26);
        btn.tag = i;
        [btn addTarget:self action:@selector(tabPressed:) forControlEvents:UIControlEventTouchUpInside];
        UILabel *l = [[UILabel alloc] initWithFrame:btn.bounds];
        l.text = titles[i];
        l.font = [UIFont boldSystemFontOfSize:10.5];
        l.textColor = [UIColor whiteColor];
        l.textAlignment = NSTextAlignmentCenter;
        [btn addSubview:l];
        [self.headerView addSubview:btn];
        [self.tabBtns addObject:btn];
    }

    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 80, w, h - 80)];
    self.scrollView.showsVerticalScrollIndicator = YES;
    [self.bgView addSubview:self.scrollView];
    [self selectTab:0];
}

- (void)updateWaveTitle {
    ApplyWaveToTitle(self.titleLayer, self.titleGrad, @"minhtruong ios", 22.0f, gWaveGlow, gWaveSpeed);
}

- (void)reloadCustomBg {
    UIImage *img = [UIImage imageWithContentsOfFile:ffCustomImagePath()];
    self.bgImage.image = img;
    self.bgImage.hidden = (img == nil);
}

- (void)tabPressed:(UIButton *)sender {
    [self selectTab:sender.tag];
}

- (void)selectTab:(NSInteger)idx {
    self.activeTab = idx;
    for (UIButton *b in self.tabBtns) {
        UILabel *l = [b.subviews firstObject];
        l.textColor = (b.tag == idx) ? [UIColor cyanColor] : [UIColor lightGrayColor];
    }
    for (UIView *v in self.scrollView.subviews) [v removeFromSuperview];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(16, 20, self.scrollView.bounds.size.width-32, 40)];
    l.textColor = [UIColor whiteColor];
    l.font = [UIFont boldSystemFontOfSize:14];
    l.text = [NSString stringWithFormat:@"Tab %ld (Demo UI)", (long)idx];
    [self.scrollView addSubview:l];
    self.scrollView.contentSize = CGSizeMake(self.scrollView.bounds.size.width, 100);
}

- (void)openPicker {
    UIViewController *root = nil;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w.isKeyWindow && w.rootViewController) { root = w.rootViewController; break; }
    }
    if (!root) root = [UIApplication sharedApplication].windows.firstObject.rootViewController;
    if (!root) return;
    PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
    cfg.filter = [PHPickerFilter imagesFilter];
    PHPickerViewController *p = [[PHPickerViewController alloc] initWithConfiguration:cfg];
    p.delegate = self;
    [root presentViewController:p animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (results.count == 0) return;
    [results.firstObject.itemProvider loadObjectOfClass:[UIImage class] completionHandler:^(id<NSItemProviderReading> obj, NSError *err) {
        if ([obj isKindOfClass:[UIImage class]]) {
            NSData *png = UIImagePNGRepresentation((UIImage *)obj);
            [png writeToFile:ffCustomImagePath() atomically:YES];
            dispatch_async(dispatch_get_main_queue(), ^{ [self reloadCustomBg]; });
        }
    }];
}

- (void)animateOpen {
    [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.5 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        self.transform = CGAffineTransformIdentity;
        self.alpha = 1.0;
    } completion:nil];
}

- (void)animateClose {
    [UIView animateWithDuration:0.2 animations:^{
        self.transform = CGAffineTransformMakeScale(0.01, 0.01);
        self.alpha = 0;
    } completion:^(BOOL f){ [self removeFromSuperview]; }];
}

@end

// ============================================================================
// HOOK UIWINDOW
// ============================================================================
%hook UIWindow
- (void)makeKeyAndVisible {
    %orig;
    static BOOL hooked = NO;
    if (!hooked) {
        hooked = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            SwiftDemoOverlay *ov = [[SwiftDemoOverlay alloc] initWithFrame:self.bounds];
            ov.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [self addSubview:ov];
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(ffToggleMenu)];
            [self addGestureRecognizer:tap];
        });
    }
}
- (void)ffToggleMenu {
    SwiftMainMenu *m = (SwiftMainMenu *)[self viewWithTag:0x53574946];
    if (!m) {
        CGFloat mw = MIN(520, self.bounds.size.width - 40);
        CGFloat mh = MIN(320, self.bounds.size.height - 40);
        m = [[SwiftMainMenu alloc] initWithFrame:CGRectMake((self.bounds.size.width-mw)/2, (self.bounds.size.height-mh)/2, mw, mh)];
        m.tag = 0x53574946;
        [self addSubview:m];
        [m animateOpen];
    } else {
        [m animateClose];
    }
}
%end
